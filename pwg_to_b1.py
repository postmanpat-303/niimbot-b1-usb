"""Convert one 50 x 30 mm PWG Raster page to the native B1 image canvas."""

import argparse
import io
import struct
from pathlib import Path

WIDTH, HEIGHT = 384, 240
HEADER_SIZE = 1796
MAX_INPUT = 512 * 1024


def read_exact(stream, count):
    value = stream.read(count)
    if len(value) != count:
        raise ValueError("Incomplete PWG raster.")
    return value


def read_page(data):
    stream = io.BytesIO(data)
    if read_exact(stream, 4) != b"RaS2":
        raise ValueError("Expected a PWG Raster (RaS2) document.")
    header = read_exact(stream, HEADER_SIZE)
    resolution = struct.unpack_from(">2I", header, 276)
    width, height = struct.unpack_from(">2I", header, 372)
    bits, depth, stride, order, color = struct.unpack_from(">5I", header, 384)
    if resolution != (203, 203) or width not in (399, 400) or height not in (239, 240):
        raise ValueError("Use 50 x 30 mm stock at 203 dpi.")
    if order != 0 or color != 18 or bits != depth or depth not in (1, 8):
        raise ValueError("Expected chunky PWG sGray with 1 or 8 bits per pixel.")
    if stride != (width * depth + 7) // 8:
        raise ValueError("Invalid PWG raster row width.")

    rows = []
    left = (width - WIDTH) // 2
    while len(rows) < height:
        repeat = read_exact(stream, 1)[0] + 1
        if repeat > height - len(rows):
            raise ValueError("PWG line repetition exceeds the page.")
        row = bytearray()
        while len(row) < stride:
            command = read_exact(stream, 1)[0]
            if command == 128:
                raise ValueError("Invalid PWG pixel run.")
            count = command + 1 if command < 128 else 257 - command
            if count > stride - len(row):
                raise ValueError("PWG pixel run exceeds the row.")
            if command < 128:
                row.extend(read_exact(stream, 1) * count)
            else:
                row.extend(read_exact(stream, count))
        if depth == 1:
            row = bytes(255 if row[x // 8] & (128 >> (x % 8)) else 0 for x in range(width))
        rows.extend([bytes(row[left:left + WIDTH])] * repeat)

    if stream.read(1):
        raise ValueError("Only one page is supported.")
    rows.extend([b"\xff" * WIDTH] * (HEIGHT - height))
    return rows


def bmp(rows):
    # 24-bit BMP with grayscale pixels, bottom row first.
    pixels = bytes(value for row in reversed(rows) for gray in row for value in (gray, gray, gray))
    return (
        struct.pack("<2sIHHI", b"BM", 54 + len(pixels), 0, 0, 54)
        + struct.pack("<IiiHHIIiiII", 40, WIDTH, HEIGHT, 1, 24, 0, len(pixels), 7992, 7992, 0, 0)
        + pixels
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raster", type=Path)
    parser.add_argument("image", type=Path)
    args = parser.parse_args()
    try:
        with args.raster.open("rb") as source:
            data = source.read(MAX_INPUT + 1)
        if len(data) > MAX_INPUT:
            raise ValueError("PWG document exceeds the single-label limit.")
        args.image.write_bytes(bmp(read_page(data)))
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
