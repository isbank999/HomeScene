#!/usr/bin/env python3
"""Author a seamless, neutral, low-contrast grain. No source photograph is edited.

The room's measured colour supplies the tint at runtime. This texture supplies
only a restrained standard grain, not a claim about an actual board pattern.
Uses only Python's standard library. Existing chair/desk textures are unchanged.
"""
import math
import pathlib
import struct
import zlib

size = 256
pixels = bytearray()
for y in range(size):
    pixels.append(0)
    v = y / size * math.tau
    for x in range(size):
        u = x / size * math.tau
        phase = 19 * u + 0.32 * math.sin(v) + 0.11 * math.sin(3 * v)
        value = round(252 + 1.6 * math.cos(phase) + 0.7 * math.cos(2 * phase) + 0.35 * math.sin(59 * u + 7 * v))
        pixels.extend([min(255, max(247, value))] * 3)

def chunk(kind, body):
    return struct.pack('>I', len(body)) + kind + body + struct.pack('>I', zlib.crc32(kind + body))

png = b'\x89PNG\r\n\x1a\n'
png += chunk(b'IHDR', struct.pack('>2I5B', size, size, 8, 2, 0, 0, 0))
png += chunk(b'IDAT', zlib.compress(bytes(pixels), 9))
png += chunk(b'IEND', b'')
target = pathlib.Path(__file__).resolve().parents[1] / 'Assets/MiniatureLibrary/grain-soft.png'
target.write_bytes(png)
print(target, len(png))
