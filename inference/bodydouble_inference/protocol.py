from __future__ import annotations

import asyncio
import json
import struct
from typing import Any, BinaryIO, Dict, Optional, Tuple


PROTOCOL_VERSION = 1


async def read_exactly(reader: asyncio.StreamReader, count: int) -> bytes:
    data = await reader.readexactly(count)
    if len(data) != count:
        raise EOFError("short read")
    return data


async def read_json_frame(reader: asyncio.StreamReader) -> Dict[str, Any]:
    header = await read_exactly(reader, 4)
    (length,) = struct.unpack(">I", header)
    if length > 1_000_000:
        raise ValueError("control frame too large")
    payload = await read_exactly(reader, length)
    return json.loads(payload.decode("utf-8"))


async def write_json_frame(writer: asyncio.StreamWriter, value: Dict[str, Any]) -> None:
    payload = json.dumps(value, separators=(",", ":")).encode("utf-8")
    writer.write(struct.pack(">I", len(payload)) + payload)
    await writer.drain()


async def read_image_request(reader: asyncio.StreamReader) -> Tuple[Dict[str, Any], Optional[bytes]]:
    header = await read_json_frame(reader)
    if header.get("operation") != "classify_screenshot":
        return header, None
    image_length_bytes = await read_exactly(reader, 8)
    (image_length,) = struct.unpack(">Q", image_length_bytes)
    if image_length > 50_000_000:
        raise ValueError("image frame too large")
    return header, await read_exactly(reader, image_length)


def read_native_message(stream: BinaryIO) -> Optional[Dict[str, Any]]:
    header = stream.read(4)
    if len(header) < 4:
        return None
    (length,) = struct.unpack("<I", header)
    payload = stream.read(length)
    if len(payload) < length:
        return None
    return json.loads(payload.decode("utf-8"))
