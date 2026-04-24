"""
コンテナ内の ROS2 Humble で topic を subscribe し、
シリアライズ済みペイロードを TCP でホスト上の jazzy_relay へ送る。
"""
from __future__ import annotations

import os
import queue
import socket
import threading
import time
import traceback
from typing import Any, List, Optional, Tuple

import rclpy
import yaml
from rclpy.executors import MultiThreadedExecutor
from rclpy.node import Node
from rclpy.qos import QoSProfile, ReliabilityPolicy
from rclpy.serialization import serialize_message
from rosidl_runtime_py.utilities import get_message

from bridge.wire import write_frame


def _load_topics(path: str) -> List[Tuple[str, str]]:
    with open(path, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f)
    entries = data.get("topics", [])
    out: List[Tuple[str, str]] = []
    for e in entries:
        name = e.get("name")
        mtype = e.get("type")
        if not name or not mtype:
            continue
        out.append((str(name), str(mtype)))
    if not out:
        raise ValueError("no valid topics in config; need list with name+type under 'topics'")
    return out


def _get_env() -> tuple[str, int, str]:
    host = os.environ.get("BRIDGE_HOST", "172.17.0.1")
    port = int(os.environ.get("BRIDGE_PORT", "7420"))
    cfg = os.environ.get("BRIDGE_CONFIG", "/app/config/topics.example.yaml")
    return host, port, cfg


class HumbleTap(Node):
    def __init__(self) -> None:
        super().__init__("humble_tap")
        self._q: "queue.Queue[Tuple[str, str, object]]" = queue.Queue(
            maxsize=int(os.environ.get("BRIDGE_QUEUE", "200"))
        )
        self._sock: Optional[socket.socket] = None
        self._sock_lock = threading.Lock()
        self._log_every = 0.0
        self._dropped = 0

    def set_socket(self, sock: Optional[socket.socket]) -> None:
        with self._sock_lock:
            self._sock = sock

    def _on_msg(self, topic: str, mtype: str, _cls: type, msg: object) -> None:
        try:
            self._q.put_nowait((topic, mtype, msg))
        except queue.Full:
            self._dropped += 1
            t = time.monotonic()
            if t - self._log_every > 5.0:
                self.get_logger().warning(
                    "bridge queue full: dropped %d messages" % self._dropped
                )
                self._log_every = t

    def sender_loop(self) -> None:
        host, port, _ = _get_env()
        self.get_logger().info("sender will connect to %s:%d" % (host, port))
        while rclpy.ok():
            s: socket.socket | None = None
            try:
                s = socket.create_connection((host, port), timeout=10.0)
                s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                self.set_socket(s)
                self.get_logger().info("connected to jazzy relay at %s:%d" % (host, port))
                while rclpy.ok():
                    try:
                        topic, mtype, msg = self._q.get(timeout=0.2)
                    except queue.Empty:
                        with self._sock_lock:
                            cur = self._sock
                        if cur is None:
                            break
                        continue
                    b = serialize_message(msg)
                    frame = write_frame(topic, mtype, b)
                    with self._sock_lock:
                        c = self._sock
                    if c is None:
                        break
                    c.sendall(frame)
            except OSError as e:
                self.get_logger().warning("socket error: %s; retry in 1s" % e)
                if s is not None:
                    try:
                        s.close()
                    except OSError:
                        pass
                s = None
                self.set_socket(None)
                time.sleep(1.0)
            except Exception:
                self.get_logger().error(traceback.format_exc())
                if s is not None:
                    try:
                        s.close()
                    except OSError:
                        pass
                s = None
                self.set_socket(None)
                time.sleep(1.0)


def main() -> None:
    _h, _p, cfg = _get_env()
    topics = _load_topics(cfg)
    rclpy.init()
    node = HumbleTap()
    qos = QoSProfile(
        depth=int(os.environ.get("BRIDGE_QOS_DEPTH", "10")),
        reliability=ReliabilityPolicy.RELIABLE,
    )
    for topic, mtype in topics:
        cls: Any = get_message(mtype)

        def _cb(msg: object, t: str = topic, m: str = mtype, c: type = cls) -> None:
            node._on_msg(t, m, c, msg)

        node.create_subscription(cls, topic, _cb, qos)
        node.get_logger().info("subscribed %s [%s]" % (topic, mtype))

    sender = threading.Thread(target=node.sender_loop, name="humble_tap_tcp", daemon=True)
    sender.start()
    ex = MultiThreadedExecutor()
    ex.add_node(node)
    try:
        ex.spin()
    except KeyboardInterrupt:
        pass
    finally:
        node.get_logger().info("shutting down")
        with node._sock_lock:
            c = node._sock
        if c is not None:
            try:
                c.close()
            except OSError:
                pass
        node.destroy_node()
        rclpy.shutdown()


if __name__ == "__main__":
    main()
