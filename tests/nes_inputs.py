"""Check native NSFe chunk bounds and compatibility controls with original programs."""
import struct
import subprocess
import sys
from fixture import append_routine, fixture
from nes_fixtures import chunk, nsfe


def probe(data):
    proc = subprocess.run([sys.argv[1], str(len(data))], input=data, capture_output=True, timeout=5)
    assert proc.returncode in (0, 1), proc.stderr
    return proc.stdout.decode().splitlines()


def tracks(data, count):
    rows = probe(data)
    assert rows[0].startswith(f"open\t{count}\t"), rows[0]
    assert len(rows) == count + 1
    return [row.split("\t") for row in rows[1:]]


def with_data(program, info=None, extra=b""):
    if info is None:
        info = struct.pack("<HHH4B", 0x8000, 0x8000, 0x8000, 0, 0, 2, 0)
    return b"NSFE" + chunk(b"INFO", info) + extra + chunk(b"DATA", program) + chunk(b"NEND", b"")


good = nsfe()
info = good[12:22]
for bad in [good[:-1], good + b"x", good[:22] + good[4:], good[:4] + good[22:],
            good[:22] + chunk(b"RATE", b"\0\0") + good[22:],
            with_data(b"\x60", extra=chunk(b"plst", b"\x02")),
            with_data(b"\x60", extra=chunk(b"time", b"123")),
            with_data(b"\x60", extra=chunk(b"tlbl", b"no terminator")),
            with_data(b"\x60", info[:7] + b"\x04" + info[8:]),
            good[:4] + struct.pack("<I4s", 0xffffffff, b"INFO"),
            with_data(b"\x60", extra=chunk(b"BANK", bytes(8)))]:
    assert probe(bad)[0].startswith("open-error")

# NMOS ISC and LAX with independent register, carry, memory and wrap checks.
raw = fixture()
code = bytes.fromhex(
    "A2 01 A9 03 85 00 A9 09 38 FF FF FF C9 05 D0 13 "
    "A0 01 BF FF FF C9 04 D0 0A E0 04 D0 06 A9 00 4C 00 80 EA 02 60"
)
append_routine(raw, 10, code)
assert all(not row[-1] for row in tracks(raw, 2))

# SAX zero page writes the AND of the two registers.
raw = fixture()
append_routine(raw, 10, bytes.fromhex("A9 0F A2 F7 87 04 A5 04 C9 07 D0 05 A9 00 4C 00 80 02"))
assert all(not row[-1] for row in tracks(raw, 2))

# Oversized unbanked DATA keeps the trailing bank. INIT switches page 9 to
# bank 8, reads the byte outside the initial CPU window, and tests it. A
# nonexistent selector must read a zero page, even if its masked alias is 0.
base = fixture()
program = bytearray(base[128:])
program.extend(bytes(0x8000 - len(program)) + b"\x37")
check = bytes.fromhex("A9 08 8D F9 5F AD 00 90 C9 37 D0 0D A9 10 8D F9 5F AD 00 90 D0 03 4C 00 80 02 60")
program[0x100:0x100 + len(check)] = check
header = struct.pack("<HHH4B", 0x8000, 0x8100, int.from_bytes(base[12:14], "little"), 0, 0, 2, 1)
assert all(not row[-1] for row in tracks(with_data(program, header), 2))
assert all("instruction" in row[-1] for row in tracks(with_data(program[:-1], header), 2))

# Timing fields have independent sentinels. Zero length can start an immediate
# fade or end immediately. Extra native tracks retain the ordinary defaults.
timed = with_data(b"\x60", extra=chunk(b"time", struct.pack("<i", 0)) + chunk(b"fade", struct.pack("<i", 100)))
rows = probe(timed)
assert rows[1].split("\t")[5:7] == ["4410", "4410"]
assert rows[2].split("\t")[5:7] == ["8158500", "220500"]
for chip, code, message in [(8, "A9 01 8D 10 50 60", "MMC5 PCM"),
                           (32, "A9 08 8D 00 C0 A9 10 8D 00 E0 60", "5B noise or envelope")]:
    hdr = struct.pack("<HHH4B", 0x8000, 0x8000, 0x8000, 0, chip, 1, 0)
    assert message in probe(with_data(bytes.fromhex(code), hdr))[1]


# Both tone and noise gates disabled: modulation of the volume register
# produces a signal on the direct path. The control keeps the level zero.
init = bytes.fromhex("A9 07 8D 00 C0 A9 3F 8D 00 E0 A9 08 8D 00 C0 60")
play = bytes.fromhex("A5 00 49 0F 85 00 8D 00 E0 60")
hdr = struct.pack("<HHH4B", 0x8000, 0x8000, 0x8000 + len(init), 0, 32, 1, 0)
direct = tracks(with_data(init + play, hdr), 1)[0]
quiet = tracks(with_data(init + play.replace(b"\x49\x0f", b"\x49\x00"), hdr), 1)[0]
assert not direct[-1] and not quiet[-1]
assert int(direct[3]) > 100 and direct[4] != quiet[4]

legacy = fixture()
legacy[5] = 255
assert all(not row[-1] for row in tracks(legacy, 2))
for offset, value in [(5, 254), (112, 1), (123, 8), (124, 1), (125, 1)]:
    variant = legacy.copy()
    variant[offset] = value
    assert probe(variant)[0].startswith("open-error")
