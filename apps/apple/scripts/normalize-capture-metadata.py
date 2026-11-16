#!/usr/bin/env python3
"""Remove stale PNG orientation metadata after capture.sh rotates framebuffer pixels.

No pixel data is decoded or changed: IDAT chunks remain byte-for-byte identical.
"""
import hashlib
import struct
import sys
from pathlib import Path

for name in sys.argv[1:]:
    path = Path(name)
    original = path.read_bytes()
    assert original[:8] == b'\x89PNG\r\n\x1a\n', path
    result = bytearray(original[:8])
    offset = 8
    before = hashlib.sha256()
    after = hashlib.sha256()
    while offset < len(original):
        length = struct.unpack('>I', original[offset:offset + 4])[0]
        kind = original[offset + 4:offset + 8]
        chunk = original[offset:offset + length + 12]
        payload = original[offset + 8:offset + length + 8]
        if kind == b'IDAT':
            before.update(chunk)
        if kind != b'eXIf' and not (kind == b'iTXt' and payload.startswith(b'XML:com.adobe.xmp')):
            result.extend(chunk)
            if kind == b'IDAT':
                after.update(chunk)
        offset += length + 12
    assert before.digest() == after.digest(), path
    path.write_bytes(result)
print(f'Normalized metadata in {len(sys.argv) - 1} PNGs; pixel bytes unchanged')
