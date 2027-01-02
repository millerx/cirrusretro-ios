"""Rebuild the original CC0 JPEG test vector. Requires cjpeg from libjpeg-turbo 3.1.1 only to regenerate."""
from pathlib import Path
import subprocess

width, height = 1830, 2100
colors = (bytes((18, 42, 83)), bytes((110, 209, 200)))
rows = [b"".join(colors[(phase + x // 128) % 2] for x in range(width)) for phase in range(2)]
ppm = f"P6\n{width} {height}\n255\n".encode() + b"".join(rows[y // 128 % 2] for y in range(height))
jpeg = subprocess.run(["cjpeg", "-baseline", "-quality", "85", "-sample", "2x2,1x1,1x1"],
                      input=ppm, check=True, stdout=subprocess.PIPE).stdout
assert jpeg[:6] == bytes.fromhex("FFD8 FFE0 0010")
# The comment is opaque. Include a fake EOI, NUL and non-UTF-8 byte.
payload = b"CC0 synthetic checkerboard \xff\xd9\x00\x80".ljust(57, b".")
comment = b"\xff\xfe" + (len(payload) + 2).to_bytes(2, "big") + payload
output = Path(__file__).resolve().parents[2] / "ios/Tests/Packages/comment-study.jpg"
output.write_bytes(jpeg[:20] + comment + jpeg[20:])
