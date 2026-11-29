"""Reproduce the original tones in the iPhone timing acceptance kit."""
from pathlib import Path
from fixture import fixture
from format_fixtures import psg, vgm


def loop_cue():
    # One second low, followed by a one-second alternating two-note loop.
    intro = bytes.fromhex("50 80 50 1c 50 90 61 44 ac")
    loop = bytes.fromhex("50 80 50 0e 61 22 56 50 80 50 07 61 22 56")
    return vgm(intro + loop + b"\x66", loop=len(intro))


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1] / "ios/Tests/Timing"
    root.mkdir(exist_ok=True)
    (root / "loop-cue.vgm").write_bytes(loop_cue())
    (root / "finite.vgm").write_bytes(psg())
    (root / "unknown.nsf").write_bytes(fixture())
