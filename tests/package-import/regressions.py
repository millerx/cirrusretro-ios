"""Exercise v2 interchange and process-death recovery with only public fixtures."""
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import sys
from zipfile import ZipFile, ZipInfo

probe, temp = sys.argv[1], Path(sys.argv[2])
fixtures = Path(__file__).resolve().parents[2] / "ios/Tests/Packages"
v1, v2 = (fixtures / name for name in ("multi-nsf.cirruspack", "nes-v2.cirruspack"))
changed = temp / "changed.cirruspack"
with ZipFile(v2) as original:
    payloads = {p: original.read(p) for p in original.namelist() if p != "manifest.json"}
    manifest = json.loads(original.read("manifest.json"))


def run(*args, status=0):
    result = subprocess.run([probe, *map(str, args)], capture_output=True, text=True)
    assert result.returncode == status, (args, result.returncode, result.stderr[:200])
    return result.stdout


def write(m, music):
    with ZipFile(changed, "w") as archive:
        for name, data in music.items():
            archive.writestr(ZipInfo(name), data)
        archive.writestr(ZipInfo("manifest.json"), json.dumps(m, separators=(",", ":")))


def chunk(name, body):
    return struct.pack("<I4s", len(body), name) + body


def native_change(path, transform, expected=1):
    music, m = dict(payloads), deepcopy(manifest)
    music[path] = transform(music[path])
    entry = next(f for f in m["files"] if f["path"] == path)
    entry["sha256"] = hashlib.sha256(music[path]).hexdigest()
    write(m, music)
    run(changed, status=expected)


for ext in (b"RATE", b"NSF2", b"VRC7", b"regn", b"mixe"):
    native_change("music/base.nsfe", lambda b: b.replace(b"taut", ext))
for extra in (chunk(b"xopt", b"") * 2, chunk(b"BANK", b"\1"),
              chunk(b"text", b"") * 4097):
    native_change("music/base.nsfe", lambda b: b[:-8] + extra + b[-8:])
native_change("music/base.nsfe", lambda b: b[:-8] + chunk(b"note", b"ok") + b[-8:], 0)
native_change("music/base.nsfe", lambda b: b + b[-8:], 0)
native_change("music/base.nsfe", lambda b: b.replace(b"Artist B\0", b"Artist B!"))
native_change("music/base.nsfe", lambda b: b.replace(chunk(b"plst", bytes([1, 0, 1, 3])), chunk(b"plst", b"\xff")))
native_change("music/base.nsfe", lambda b: b.replace(chunk(b"psfx", b"\x03"), chunk(b"psfx", b"")))
native_change("music/mmc5.nsfe", lambda b: b.replace(chunk(b"BANK", bytes([0, 1])), chunk(b"BANK", bytes(2))))
native_change("music/mmc5.nsfe", lambda b: b[:19] + bytes([40]) + b[20:])
for offset in (112, 122, 123, 124, 125, 126, 127):
    native_change("music/legacy.nsf", lambda b: b[:offset] + b"\x01" + b[offset+1:])

# Same bytes at a second path cannot acquire a second payload identity.
m, music = deepcopy(manifest), dict(payloads)
alias = dict(m["files"][0], path="music/alias.nsf")
m["files"].append(alias)
music[alias["path"]] = music[m["files"][0]["path"]]
write(m, music)
run(changed, status=1)

# Per-array aggregate, archive member limit and v1's tighter envelope.
m = deepcopy(manifest)
m["games"] *= 2049
write(m, payloads)
run(changed, status=1)
write(manifest, {f"music/study-{n}.nsf": b"x" for n in range(2049)})
run(changed, status=1)
with ZipFile(v1) as original:
    m = json.loads(original.read("manifest.json"))
    with ZipFile(changed, "w") as package:
        package.writestr(ZipInfo("manifest.json"), json.dumps(m) + " " * (1 << 20))
        package.writestr(ZipInfo("music/study.nsf"), original.read("music/study.nsf"))
run(changed, status=1)

# Two valid standalone archives can still disagree on a native binding.
m = deepcopy(manifest)
tracks = m["games"][0]["soundtracks"][0]["tracks"]
tracks[0]["index"], tracks[1]["index"] = 2, 1
write(m, payloads)
run(changed)
run(v1, changed, status=1)

# Re-open on both sides of the atomic pointer replacement.
for phase, revision in [("incoming", 1), ("staged", 1), ("published", 2)]:
    root = temp / phase
    run("--recovery", root, "install", v1)
    run("--recovery", root, phase, v2, status=42)
    assert run("--recovery", root, "read").strip() == str(revision)
    base = root / "CirrusCollections"
    assert not list(base.glob(".incoming-*"))
    assert len(list((base / "multi-nsf").iterdir())) == 2
    run("--recovery", root, "install", v2)
    assert run("--recovery", root, "read").strip() == "2"


# V1-only aliases and retired payloads on another console both prevent
# migration, including when all retained v2 files are individually valid.
with ZipFile(v1) as original:
    pilot = json.loads(original.read("manifest.json"))
    songs = {"music/study.nsf": original.read("music/study.nsf")}
m = deepcopy(pilot)
track = m["games"][0]["soundtracks"][0]["tracks"][0]
m["games"][0]["soundtracks"][0]["tracks"].append(dict(track, id="alias"))
write(m, songs)
run(changed)
run(changed, v2, status=1)
with ZipFile(fixtures / "single-vgm.cirruspack") as other:
    genesis = json.loads(other.read("manifest.json"))
    for f in genesis["files"]:
        songs[f["path"]] = other.read(f["path"])
    m = deepcopy(pilot)
    m["files"] += genesis["files"]
    disc = deepcopy(genesis["games"][0]["soundtracks"][0])
    disc["id"] = "retired-genesis"
    for t in disc["tracks"]:
        t["id"] = "genesis-" + t["id"]
    m["games"][0]["soundtracks"].append(disc)
    write(m, songs)
    run(changed)
    run(changed, v2, status=1)
    genesis.update(schema_version=2, console="genesis", revision=2)
    genesis_songs = {f["path"]: songs[f["path"]] for f in genesis["files"]}
    write(genesis, genesis_songs)
    run(changed)
    genesis["games"][0]["soundtracks"][0]["tracks"][0]["duration_ms"] = 0
    write(genesis, genesis_songs)
    run(changed, status=1)

spc = (fixtures.parent / "Timing/brr.spc").read_bytes()
m = deepcopy(manifest)
m.update(console="snes")
m["files"] = [dict(m["files"][0], path="music/study.spc", sha256=hashlib.sha256(spc).hexdigest())]
disc = m["games"][0]["soundtracks"][0]
m["games"][0]["soundtracks"] = [disc]
disc["tracks"] = [dict(disc["tracks"][0], file="music/study.spc")]
write(m, {"music/study.spc": spc})
run(changed)
disc["tracks"][0]["fade_ms"] = -1
write(m, {"music/study.spc": spc})
run(changed, status=1)

# Historical reuse after an intermediate revision retired a soundtrack and
# its payload. A direct pairwise comparison alone would miss this case.
m = deepcopy(manifest)
m["revision"] = 3
m["games"][0]["soundtracks"] = [s for s in m["games"][0]["soundtracks"] if s["id"] != "disc-base"]
m["files"] = [f for f in m["files"] if f["path"] != "music/base.nsfe"]
write(m, {f["path"]: payloads[f["path"]] for f in m["files"]})
retired = temp / "retired.cirruspack"
changed.rename(retired)
m = deepcopy(manifest)
m["revision"] = 4
write(m, payloads)
run(v2, retired, changed, status=1)
print("Public package profile, migration and process-recovery regressions passed")
