"""Reproduce the original tones in the iPhone timing acceptance kit."""
from pathlib import Path
from fixture import fixture
from format_fixtures import dac, fm_note, psg, spc, vgm


def loop_cue():
    # One second low, followed by a one-second alternating two-note loop.
    intro = bytes.fromhex("50 80 50 1c 50 90 61 44 ac")
    loop = bytes.fromhex("50 80 50 0e 61 22 56 50 80 50 07 61 22 56")
    return vgm(intro + loop + b"\x66", loop=len(intro))


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1] / "ios/Tests/Timing"
    root.mkdir(exist_ok=True)
    tagged = spc()
    tagged[0x9e:0xa8] = b"11/29/2026"
    tagged[0xa9:0xb1] = b"01002000"  # Ten seconds plus a two-second authored fade.
    (root / "brr.spc").write_bytes(tagged)
    (root / "dac-loop.vgm").write_bytes(dac())
    # Shift FM pitch halfway through. A separate mixed-chip stream also
    # changes Game Gear PSG stereo routing at the cue.
    fm = fm_note()[0x40:-4]
    wait = bytes.fromhex("61 44 ac") * 6
    shift = bytes.fromhex("52 a4 25 52 a0 60")
    (root / "fm-cue.vgm").write_bytes(vgm(fm + wait + shift + wait + b"\x66", fm=True))
    stereo = bytes.fromhex("4f 10 50 80 50 0e 50 90")
    right = bytes.fromhex("4f 01")
    (root / "stereo.vgm").write_bytes(vgm(stereo + wait + right + wait + b"\x66"))
    (root / "mixed.vgm").write_bytes(vgm(stereo + fm + wait + right + shift + wait + b"\x66", fm=True))
    (root / "loop-cue.vgm").write_bytes(loop_cue())
    (root / "finite.vgm").write_bytes(psg())
    (root / "unknown.nsf").write_bytes(fixture())
