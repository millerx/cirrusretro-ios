"""Original NES signals. Permission to reproduce, modify and redistribute
these fixtures and their rendered audio is granted for any purpose.
"""
import struct
from pathlib import Path
from fixture import fixture


def chunk(name, data):
    return struct.pack("<I4s", len(data), name) + data


def nsfe(chip=0):
    nsf = fixture()
    code = bytes(nsf[128:])
    if chip == 8:
        # Only MMC5 pulse 2 is audible. The base APU receives no writes.
        for old, new in [(0x4015, 0x5015), (0x4000, 0x5004), (0x4001, 0x5005),
                         (0x4002, 0x5006), (0x4003, 0x5007)]:
            code = code.replace(struct.pack("<H", old), struct.pack("<H", new))
        code = code.replace(bytes.fromhex("A9 01 8D 15 50"), bytes.fromhex("A9 02 8D 15 50"))
    if chip == 32:
        # 5B tone C, period 127 or 64 (~440 or ~874 Hz). No base APU writes.
        code = bytearray.fromhex("AA")
        for reg, value in [(7, 0x3b), (5, 0), (10, 15), (4, None)]:
            code.extend([0xa9, reg, 0x8d, 0, 0xc0])
            if value is None:
                code.extend([0xbd, 0, 0])
                operand = len(code) - 2
            else:
                code.extend([0xa9, value])
            code.extend([0x8d, 0, 0xe0])
        code.extend([0x60, 0x60, 127, 64])
        struct.pack_into("<H", code, operand, 0x8000 + len(code) - 2)
        struct.pack_into("<H", nsf, 12, 0x8000 + len(code) - 3)
    info = bytes(nsf[8:14]) + bytes([0, chip, 2, 1])
    # Repeat native 1 and omit native 0. Both must still play at their own pitch.
    return (b"NSFE" + chunk(b"INFO", info) + chunk(b"auth", b"Expansion pair\0Cirrus Retro\0Original tone\0Fixture author\0")
            + chunk(b"plst", bytes([1, 1])) + chunk(b"tlbl", b"Low\0High\0")
            + chunk(b"time", struct.pack("<ii", 2000, -1)) + chunk(b"fade", struct.pack("<ii", 1000, 0))
            + chunk(b"DATA", code) + chunk(b"NEND", b""))


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1] / "ios/Tests/Timing"
    for chip, name in [(0, "native"), (8, "mmc5"), (32, "sunsoft")]:
        (root / (name + ".nsfe")).write_bytes(nsfe(chip))
    legacy = fixture()
    legacy[5] = 255
    (root / "legacy.nsf").write_bytes(legacy)
