"""Write reproducible iPhone acceptance packs from the Player's redistributable test tones."""
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile, ZipInfo

from fixture import fixture
from format_fixtures import spc, vgm

DEST = Path(__file__).resolve().parents[1] / "ios/Tests/Packages"


def write(name, collection, revision, payloads, tracks, *, bad_hash=False):
    inventory = [
        dict(path=path, sha256=hashlib.sha256(data).hexdigest(), source_region="unknown",
             source="Original Cirrus Retro Player synthetic fixture",
             rights="Use, modify, copy and redistribute for any purpose")
        for path, data in sorted(payloads.items())
    ]
    if bad_hash:
        inventory[0]["sha256"] = "0" * 64
    soundtrack = dict(id="tones", title="Test tones", tracks=[
        dict(id=key, title=title, file=path, index=index) for key, title, path, index in tracks
    ])
    manifest = dict(schema_version=1, collection_id=collection, revision=revision,
                    games=[dict(id="lab", title="Listening lab", release_region="world",
                                soundtracks=[soundtrack])], files=inventory)
    with ZipFile(DEST / (name + ".cirruspack"), "w") as archive:
        for path, data in sorted({**payloads, "manifest.json": json.dumps(manifest, indent=2).encode()}.items()):
            entry = ZipInfo(path)
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, data)


if __name__ == "__main__":
    pulse = "music/pulse.nsf"
    tracks = [("low", "Low · 440 Hz", pulse, 1), ("high", "High · 881 Hz", pulse, 2)]
    write("pitch-r1", "pitch-pair", 1, {pulse: fixture()}, tracks)
    new_path = "music/pair.nsf"
    revised = [(key, title + " (revised)", new_path, n) for key, title, _, n in reversed(tracks)]
    write("pitch-r2", "pitch-pair", 2, {new_path: fixture()}, revised)
    write("pitch-conflict", "pitch-pair", 2, {pulse: fixture()}, tracks)
    write("pitch-bad-checksum", "pitch-pair", 3, {pulse: fixture()}, tracks, bad_hash=True)
    # Same original PSG square as format_fixtures.psg, in the narrower v1.00 envelope.
    tone = vgm(bytes.fromhex("50 80 50 0E 50 90 61 44 AC 66"))
    tone[8:12] = (0x100).to_bytes(4, "little")
    tone[0x34:0x38] = bytes(4)
    write("chip-pair", "chip-pair", 1, {"music/brr.spc": spc(), "music/psg.vgm": tone},
          [("brr", "BRR pulse", "music/brr.spc", 1), ("psg", "One-second PSG", "music/psg.vgm", 1)])
