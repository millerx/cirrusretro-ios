"""Write one original, audible B6C-scale test archive to a new local path."""
import hashlib
import json
from pathlib import Path
import struct
import sys
from zipfile import ZipFile, ZipInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from fixture import fixture


def chunk(name, body):
    return struct.pack("<I4s", len(body), name) + body


def write(path):
    games, files = [], []
    tone = fixture()
    # Extend the original pitch table to cover every native selection.
    program = tone[128:] + bytes(range(100, 129)) + bytes(20_000)
    with ZipFile(path, "x") as archive:
        for n in range(716):
            count = 29 + (n < 70)
            # 10,663 audible positions, followed by a marked effect in each list.
            positions = 14 + (n < 639)
            playlist = bytes([1, 0, 1] + list(range(2, positions - 1)) + [count - 1])
            name = f"music/tone-{n}.nsfe"
            info = tone[8:14] + bytes([0, 0, count, 0])
            payload = (b"NSFE" + chunk(b"INFO", info) + chunk(b"DATA", program)
                       + chunk(b"auth", f"Tone {n}\0Test ensemble\0Original\0Player\0".encode())
                       + chunk(b"plst", playlist) + chunk(b"psfx", bytes([count - 1]))
                       + chunk(b"NEND", b""))
            archive.writestr(ZipInfo(name), payload)
            files.append(dict(path=name, sha256=hashlib.sha256(payload).hexdigest(), source_region="world",
                              source="Original Player two-pitch signal", rights="Redistributable synthetic fixture"))
            tracks = [dict(file=name, index=i, id=f"track-{n}-{i}", title=f"Tone {n}, native {i}")
                      for i in range(1, count + 1)]
            games.append(dict(id=f"game-{n}", title=f"Game {n}", release_region="world", soundtracks=[
                dict(id=f"disc-{n}", title=f"Study {n}", tracks=tracks)]))
        manifest = dict(schema_version=2, console="nes", collection_id="scale-study", revision=1, games=games, files=files)
        archive.writestr(ZipInfo("manifest.json"), json.dumps(manifest, separators=(",", ":")))


if __name__ == "__main__":
    write(sys.argv[1])
