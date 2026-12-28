"""Check the GPU demo's complete VGA scanouts, including the buffer swap."""

from pathlib import Path
import struct
import sys
import zlib


def read_scanlines(path):
    """The Verilator receiver writes RGB8 PNGs with an unfiltered row format."""
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path} has an invalid PNG signature")

    offset = 8
    compressed = bytearray()
    while offset < len(data):
        size, kind = struct.unpack_from(">I4s", data, offset)
        payload = data[offset + 8:offset + 8 + size]
        if kind == b"IHDR" and struct.unpack(">IIBBBBB", payload) != (640, 480, 8, 2, 0, 0, 0):
            raise ValueError(f"{path} must contain 640x480 RGB8 pixels")
        if kind == b"IDAT":
            compressed.extend(payload)
        offset += size + 12

    return zlib.decompress(compressed)


def expected_scanout(index):
    """Expand each source pixel twice on each axis, as in VGA QVGA mode."""
    left = 0xf43 - index * 0xf0
    right = 0x4bf + index * 0xef
    frame = bytearray()
    for scanline in range(240):
        y = 239 - scanline if index % 2 else scanline
        row = bytearray([0])
        for x in range(320):
            color = 0x123
            if 40 <= x < 280 and 30 <= y < 210:
                # The diagonal joins (280, 30) and (40, 210) in the source image
                color = left if 3 * (279.5 - x) > 4 * (y - 29.5) else right
            rgb = bytes(17 * ((color >> shift) & 15) for shift in (8, 4, 0))
            row.extend(rgb * 2)
        frame.extend(row * 2)
    return frame


def check_frames(directory):
    frames = sorted(directory.glob("frame_*.png"))
    if len(frames) != 8:
        raise SystemExit(f"FAIL expected eight frames in {directory}, got {len(frames)}")

    for index, path in enumerate(frames):
        if read_scanlines(path) != expected_scanout(index):
            raise SystemExit(f"FAIL unexpected pixels or scene order in {path}")

    print(f"PASS all pixels in {len(frames)} VGA frames in {directory}")


if __name__ == "__main__":
    check_frames(Path(sys.argv[1]))
