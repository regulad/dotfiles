#!/usr/bin/env python3
"""Writes the EDID a virtual display is forced on with (docs/remote-access.md),
system/etc/firmware/edid/virtual-2560x1440.bin; with --check, fails where the
committed file is not what this writes.

An EDID 1.4 base block (VESA E-EDID 1.4) for a 27" 2560x1440 DisplayPort
monitor: 120 Hz preferred and 60 Hz, both VESA CVT 1.2 reduced blanking
version 1, whose spare lines go into the back porch. Version 2 puts them into
the front porch, which at 120 Hz overflows a detailed timing's six bits."""

import pathlib
import sys

OUT = pathlib.Path(__file__).resolve().parent.parent / "system/etc/firmware/edid/virtual-2560x1440.bin"
WIDTH, HEIGHT = 2560, 1440
WIDTH_MM, HEIGHT_MM = 597, 336


def detailed_timing(refresh):
    # CVT reduced blanking version 1: a 160 pixel horizontal blank (48 front
    # porch, 32 sync), at least 460 us of vertical blank, a 3 line vertical
    # front porch, 5 lines of sync for 16:9, and a clock in 0.25 MHz steps.
    hblank, hfront, hsync = 160, 48, 32
    vfront, vsync = 3, 5
    line_us = (1e6 / refresh - 460) / HEIGHT
    vblank = int(460 / line_us) + 1
    clock_khz = int(refresh * (WIDTH + hblank) * (HEIGHT + vblank) / 1000 / 250) * 250
    clock = clock_khz // 10
    return bytes(
        [
            clock & 0xFF,
            clock >> 8,
            WIDTH & 0xFF,
            hblank & 0xFF,
            (WIDTH >> 8) << 4 | hblank >> 8,
            HEIGHT & 0xFF,
            vblank & 0xFF,
            (HEIGHT >> 8) << 4 | vblank >> 8,
            hfront & 0xFF,
            hsync & 0xFF,
            (vfront & 0xF) << 4 | vsync & 0xF,
            (hfront >> 8) << 6 | (hsync >> 8) << 4 | (vfront >> 4) << 2 | vsync >> 4,
            WIDTH_MM & 0xFF,
            HEIGHT_MM & 0xFF,
            (WIDTH_MM >> 8) << 4 | HEIGHT_MM >> 8,
            0,  # no border
            0,
            0x1A,  # digital separate sync, hsync positive, vsync negative
        ]
    )


def chromaticity():
    # sRGB's primaries and D65 white point, as 10-bit fractions.
    xy = [0.640, 0.330, 0.300, 0.600, 0.150, 0.060, 0.3127, 0.3290]
    v = [round(n * 1024) for n in xy]
    low = [sum((v[4 * i + j] & 3) << (6 - 2 * j) for j in range(4)) for i in range(2)]
    return bytes(low + [n >> 2 for n in v])


def edid():
    block = bytearray(b"\x00\xff\xff\xff\xff\xff\xff\x00")
    # Manufacturer "LNX", three 5-bit letters; product 0x1440; no serial number.
    block += ((12 << 10) | (14 << 5) | 24).to_bytes(2, "big")
    block += (0x1440).to_bytes(2, "little") + bytes(4)
    block += bytes([0, 2026 - 1990])  # no week, year of the model
    block += bytes([1, 4])  # EDID 1.4
    block += bytes([0xA5, WIDTH_MM // 10, HEIGHT_MM // 10])  # digital, 8 bpc, DisplayPort
    block += bytes([220 - 100, 0x06])  # gamma 2.2; sRGB, preferred timing is native
    block += chromaticity()
    block += bytes(3) + b"\x01\x01" * 8  # no established or standard timings
    block += detailed_timing(120) + detailed_timing(60)
    block += b"\x00\x00\x00\xfc\x00" + b"Virtual\n".ljust(13, b" ")  # its name
    block += b"\x00\x00\x00\x10\x00" + bytes(13)  # an unused descriptor
    block += bytes(1)  # no extension blocks
    block.append(-sum(block) % 256)
    assert len(block) == 128
    return bytes(block)


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        if not OUT.is_file() or OUT.read_bytes() != edid():
            sys.exit(f"error: {OUT} is not what {pathlib.Path(__file__).name} writes")
    elif not sys.argv[1:]:
        OUT.parent.mkdir(parents=True, exist_ok=True)
        OUT.write_bytes(edid())
        print(OUT)
    else:
        sys.exit(f"usage: {pathlib.Path(__file__).name} [--check]")
