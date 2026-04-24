"""Binary frame format: ROS2 ser/de over TCP (DDS/RMW 以外の中間層)。"""
from __future__ import annotations

import struct
from typing import Optional, Tuple

MAGIC = b'H2J1'
_HEADER = struct.Struct("!2H I")  # topic_len, type_len, payload_len (2+2+4, big-endian)


def write_frame(
    topic: str,
    msg_type: str,
    payload: bytes,
) -> bytes:
    t = topic.encode("utf-8")
    m = msg_type.encode("utf-8")
    if len(t) > 0xFFFF or len(m) > 0xFFFF:
        raise ValueError("topic or type string too long for frame")
    return MAGIC + _HEADER.pack(len(t), len(m), len(payload)) + t + m + payload


def try_parse_one_frame(
    buf: bytearray,
) -> Tuple[Optional[Tuple[str, str, bytes]], bytearray]:
    """
    成功時 (topic, msg_type, payload) と、残りバッファ（消費後）。
    不完全なら (None, original_buf) を返す（消費しない）。
    """
    if len(buf) < 12:
        return None, buf
    if buf[0:4] != MAGIC:
        raise ValueError("invalid frame magic; stream desync?")
    topic_len, type_len, pay_len = _HEADER.unpack_from(buf, 4)
    need = 12 + topic_len + type_len + pay_len
    if len(buf) < need:
        return None, buf
    p = 12
    topic = bytes(buf[p : p + topic_len]).decode("utf-8")
    p += topic_len
    mtype = bytes(buf[p : p + type_len]).decode("utf-8")
    p += type_len
    payload = bytes(buf[p : p + pay_len])
    rest: bytearray = bytearray()
    if len(buf) > need:
        rest.extend(buf[need:])
    return (topic, mtype, payload), rest
