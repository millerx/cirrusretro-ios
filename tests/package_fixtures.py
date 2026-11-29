"""Write reproducible iPhone acceptance packs from the Player's redistributable test tones."""
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile, ZipInfo

from fixture import fixture
from format_fixtures import spc, vgm

DEST = Path(__file__).resolve().parents[1] / "ios/Tests/Packages"


def write_catalog(name, collection, revision, payloads, games, *, bad_hash=False, compact=False):
    inventory = [
        dict(path=path, sha256=hashlib.sha256(data).hexdigest(), source_region="unknown",
             source="Original Cirrus Retro Player synthetic fixture",
             rights="Use, modify, copy and redistribute for any purpose")
        for path, data in sorted(payloads.items())
    ]
    if bad_hash:
        inventory[0]["sha256"] = "0" * 64
    manifest = dict(schema_version=1, collection_id=collection, revision=revision, games=games, files=inventory)
    contents = {**payloads, "manifest.json": json.dumps(manifest, indent=None if compact else 2).encode()}
    with ZipFile(DEST / (name + ".cirruspack"), "w") as archive:
        for path, data in sorted(contents.items()):
            entry = ZipInfo(path)
            entry.create_system = 3
            entry.external_attr = 0o100644 << 16
            archive.writestr(entry, data)


def soundtrack(key, title, tracks):
    return dict(id=key, title=title, tracks=[
        dict(id=track, title=label, file=path, index=index) for track, label, path, index in tracks
    ])


def game(key, title, *soundtracks):
    return dict(id=key, title=title, release_region="world", soundtracks=list(soundtracks))


def write(name, collection, revision, payloads, tracks, *, bad_hash=False):
    games = [game("lab", "Listening lab", soundtrack("tones", "Test tones", tracks))]
    write_catalog(name, collection, revision, payloads, games, bad_hash=bad_hash)


def hierarchy(pulse):
    def atlas(revised):
        title = "Atlas Suite (revised)" if revised else "Atlas Suite"
        low = ("beacon-low", "Café Beacon Low", pulse, 1)
        high = ("beacon-high", "Beacon High", pulse, 2)
        tracks = [high, low] if revised else [low, high]
        suite = soundtrack("atlas-suite", title, tracks)
        extras = soundtrack("atlas-extras", "Bonus Tones", [("bonus", "Bonus High", pulse, 2)])
        albums = [extras, suite] if revised else [suite, extras]
        return game("atlas", "Zéphyr Atlas", *albums)

    harbor = game("harbor", "Amber Harbor", soundtrack("harbor-suite", "Harbor Suite", [
        ("harbor-low", "Harbor Low", pulse, 1)
    ]))
    payload = {pulse: fixture()}
    write_catalog("hierarchy-r1", "listening-atlas", 1, payload, [atlas(False), harbor])
    write_catalog("hierarchy-r2", "listening-atlas", 2, payload, [harbor, atlas(True)])

    games = []
    for g in range(64, 0, -1):
        albums = []
        for a in range(3, 0, -1):
            prefix = f"sector-{g:02}-{a}"
            tracks = [
                (f"{prefix}-{t:02}", f"Signal {g:02}.{a}.{t:02}", pulse, 2 if t % 2 == 0 else 1)
                for t in range(16, 0, -1)
            ]
            albums.append(soundtrack(prefix, f"Relay {g:02}.{a}", tracks))
        games.append(game(f"sector-{g:02}", f"Sector {g:02}", *albums))
    write_catalog("signal-grid", "signal-grid", 1, payload, games, compact=True)


if __name__ == "__main__":
    pulse = "music/pulse.nsf"
    hierarchy(pulse)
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
