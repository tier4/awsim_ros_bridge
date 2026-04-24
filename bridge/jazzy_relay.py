"""
ホスト上の ROS2 Jazzy で待ち受け、TCP で届いたシリアライズ済みメッセージを
同じ型名の topic へ publish する。
受信は別スレッド、配信はタイマ上で rclpy のコンテキストから実行する。
"""
from __future__ import annotations

import os
import queue
import select
import socket
import sys
import threading
import traceback
from typing import Any, Dict, Optional, Type

import rclpy
from rclpy.node import Node
from rclpy.publisher import Publisher
from rclpy.qos import QoSProfile, ReliabilityPolicy
from rclpy.serialization import deserialize_message
from rosidl_runtime_py.utilities import get_message

from bridge.wire import try_parse_one_frame


def _as_pub_key(topic: str, mtype: str) -> str:
    return "%s#%s" % (topic, mtype)


def _listen_addr() -> tuple:
    return (
        os.environ.get("BRIDGE_LISTEN", "0.0.0.0"),
        int(os.environ.get("BRIDGE_PORT", "7420")),
    )


class JazzyRelay(Node):
    def __init__(self) -> None:
        super().__init__("jazzy_relay")
        depth = int(os.environ.get("BRIDGE_QOS_DEPTH", "10"))
        self._qos = QoSProfile(
            depth=depth, reliability=ReliabilityPolicy.RELIABLE
        )
        self._pubs: Dict[str, Publisher] = {}
        self._type_cache: Dict[str, Type[Any]] = {}
        self._pending: "queue.Queue[tuple[str, str, bytes]]" = queue.Queue(
            maxsize=int(os.environ.get("BRIDGE_QUEUE", "200"))
        )
        self._server_sock: Optional[socket.socket] = None
        self.create_timer(0.001, self._drain_queue)  # 1ms: 高頻度時は都度掃き出し

    def _drain_queue(self) -> None:
        n = 0
        max_per_tick = int(os.environ.get("BRIDGE_PUMP_BUDGET", "100"))
        while n < max_per_tick:
            try:
                t, m, p = self._pending.get_nowait()
            except queue.Empty:
                return
            n += 1
            try:
                self._do_publish(t, m, p)
            except Exception as e:  # noqa: BLE001
                self.get_logger().error("drop frame on %r: %r" % (t, e))
                self.get_logger().error(traceback.format_exc())

    def get_msg_class(self, mtype: str) -> Type[Any]:
        if mtype not in self._type_cache:
            self._type_cache[mtype] = get_message(mtype)
        return self._type_cache[mtype]

    def _do_publish(self, topic: str, mtype: str, payload: bytes) -> None:
        cls = self.get_msg_class(mtype)
        k = _as_pub_key(topic, mtype)
        if k not in self._pubs:
            p = self.create_publisher(cls, topic, self._qos)
            self._pubs[k] = p
        msg: Any = deserialize_message(payload, cls)
        self._pubs[k].publish(msg)

    def enqueue(self, topic: str, mtype: str, payload: bytes) -> None:
        try:
            self._pending.put_nowait((topic, mtype, payload))
        except queue.Full:
            self.get_logger().warning("relay input queue is full: dropping a frame")


def _handle_client(sock: socket.socket, node: JazzyRelay) -> None:
    buf = bytearray()
    while rclpy.ok():
        r, _, _ = select.select([sock], [], [], 0.5)
        if not r:
            continue
        chunk = sock.recv(65536)
        if not chunk:
            break
        buf.extend(chunk)
        while True:
            try:
                parsed, rest = try_parse_one_frame(buf)
            except ValueError as e:
                node.get_logger().error("invalid stream: %s" % (e,))
                return
            if parsed is None:
                break
            t, m, p = parsed
            buf = rest
            node.enqueue(t, m, p)
            if len(buf) < 1:
                break


def _server_thread(node: JazzyRelay, host: str, port: int) -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM, 0)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        srv.bind((host, port))
    except OSError as e:
        node.get_logger().error("bind %s:%d failed: %s" % (host, port, e))
        return
    srv.listen(1)
    node._server_sock = srv
    srv.settimeout(0.5)
    try:
        while rclpy.ok():
            try:
                ch, addr = srv.accept()
            except socket.timeout:
                continue
            node.get_logger().info("client connected: %r" % (addr,))
            try:
                ch.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                _handle_client(ch, node)
            except OSError as e:
                node.get_logger().warning("client: %r" % (e,))
            finally:
                try:
                    ch.close()
                except OSError:
                    pass
                node.get_logger().info("client disconnected")
    finally:
        try:
            srv.close()
        except OSError:
            pass


def _main_loop() -> int:
    host, port = _listen_addr()
    rclpy.init()
    node = JazzyRelay()
    node.get_logger().info("listening (will bind) on %s:%d (TCP)" % (host, port))
    st = threading.Thread(
        target=_server_thread, args=(node, host, port), name="jazzy_tcp", daemon=True
    )
    st.start()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        s = node._server_sock
        if s is not None:
            try:
                s.close()
            except OSError:
                pass
        st.join(timeout=2.0)
        node.destroy_node()
        rclpy.shutdown()
    return 0


def main() -> int:
    try:
        return _main_loop()
    except Exception:  # noqa: BLE001
        print(traceback.format_exc(), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
