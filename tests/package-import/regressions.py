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

# Builder 0.6.1. Keep these tests hermetic, including on-demand references.
import zlib

v3, plain, live = [fixtures / f"{stem}-v3.cirruspack" for stem in ("nes", "plain", "libretro")]
for line in Path(__file__).with_name("builder-v3.sha256").read_text().splitlines():
    digest, name = line.split()
    assert hashlib.sha256((fixtures / name).read_bytes()).hexdigest() == digest
    if name.startswith("invalid-"):
        run(v2, fixtures / name, status=1)
assert run(v1, v2, v3, live, live).count("rows 16 positions 12") == 4
track_open = fixtures / "track-open-v3.cirruspack"
assert run(v2, v3, live, track_open, track_open).count("rows 16 positions 12") == 5
run(track_open, live, status=1)
with ZipFile(track_open) as f:
    study = json.loads(f.read("manifest.json"))
    track_members = {k: f.read(k) for k in f.namelist() if k != "manifest.json"}
for field, values in {
    "cover": ["study.jpg", "nes_.jpg", "nes_-a.jpg", "nes_a.jpg\n", "nes_a.jpeg", "nes_a.JPG",
              "nes_%41.jpg", "nes_a/b.jpg", "nes_a..jpg", "nes_a.jpg?x", "nes_" + "a"*117 + ".jpg"],
    "provider": ["Zophar", "Zophar’s Domain", "Libretro Thumbnails"],
    "index": [None, {"as_of": "2027-01-01", "sha256": "f"*64}],
    "access": ["test-only", "on-demand", "TRACK-OPEN"],
    "base_url": [study["box_art"]["base_url"].replace("net/", "net:443/"),
                 study["box_art"]["base_url"].replace("fi.", "user@fi."),
                 study["box_art"]["base_url"] + "../"]
}.items():
    for value in values:
        broken = deepcopy(study)
        (broken["games"][0] if field=="cover" else broken["box_art"])[field] = value
        write(broken, track_members)
        run(live, changed, status=1)
run(v1, v3)
run(v2, plain)
run(v3, plain, status=1)
with ZipFile(live) as f:
    remote = json.loads(f.read("manifest.json"))
    photo = f.read("artwork/console.png")
    members = {k: f.read(k) for k in f.namelist() if k != "manifest.json"}
remote["schema_version"] = remote.pop("schema_version")
assert remote["box_art"]["index"]["sha256"] == hashlib.sha256((fixtures / "synthetic-boxarts.html").read_bytes()).hexdigest()
write(remote, members)
run(changed)
for location, key, values in [
    ((), "schema_version", (1, 2, 4, None)),
    ((), "console_image", (None, {}, "delete")),
    ((), "box_art", ("delete", None)),
    (("box_art",), "access", ("test-only", "offline-only", None)),
    (("box_art",), "provider", ("libretro thumbnails", " ")),
    (("box_art",), "rights", ("", None)),
    (("box_art",), "index", ("delete", None)),
    (("box_art", "index"), "sha256", ("A"*64, "0"*63, "0"*64+"\n")),
    (("box_art", "index"), "as_of", ("2026-02-29", "0000-04-31", "2026-1-01")),
    (("games", 0), "cover", ("delete", ".", "../a.png", "a%20b.png", "a.png\n", "a.PNG", "a"*252+".png", "ä.png", "a?b.png")),
    (("console_image",), "sha256", ("a"*64, "")),
    (("console_image",), "media_type", ("image/jpeg", "image/webp")),
    (("console_image", "credit"), "license", ("CC BY-SA 3.0",)),
    (("console_image", "credit"), "author", (" ", "a"*257, "delete")),
    (("console_image", "credit"), "license_url", ("http://invalid",)),
    (("console_image", "credit"), "extra", ("x",)),
    (("box_art",), "base_url", tuple(remote["box_art"]["base_url"].replace(a,b) for a,b in [
        ("Nintendo%20Entertainment", "Super%20Nintendo%20Entertainment"),
        ("https:", "http:"), (".com/", ".com:443/"), (".com/", ".com./"),
        ("Named_", "named_"), ("thumbnails", "user@thumbnails"), ("%20", " ")])),
]:
    for value in values:
        m = deepcopy(remote)
        obj = m
        for part in location:
            obj = obj[part]
        if value == "delete":
            del obj[key]
        else:
            obj[key] = value
        write(m, members)
        run(changed, status=1)

m = deepcopy(remote)
m["box_art"] = dict(base_url="https://fi.zophar.net/soundcovers/nintendo-nes-nsf/",
                    provider="Offline", rights="Reference only", access="offline-only")
m["games"][0]["cover"] = "study.jpg"
write(m, members)
run(changed)
m["revision"] = 5
m["games"][0]["soundtracks"][0]["tracks"][0]["id"] = "new-id"
write(m, members)
run(live, changed, status=1)
write(dict(manifest, revision=5), payloads)
run(live, changed, status=1)
write(remote, payloads)
run(changed, status=1)
write(remote, {**members, "artwork/console.jpg": photo})
run(changed, status=1)
write(manifest, members)
run(changed, status=1)

def png_chunk(tag, body):
    return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", zlib.crc32(tag+body))


def reject_photo(blob, jpg=False):
    m = deepcopy(remote)
    name = "artwork/console.jpg" if jpg else "artwork/console.png"
    m["console_image"].update(path=name, media_type="image/jpeg" if jpg else "image/png",
                              sha256=hashlib.sha256(blob).hexdigest())
    write(m, {**payloads, name: blob})
    run(changed, status=1)


for blob in [photo[:-1], photo+b"x", photo[:32]+bytes([photo[32]^1])+photo[33:],
             photo[:33]+png_chunk(b"acTL", bytes(8))+photo[33:],
             photo[:33]+png_chunk(b"IDAT", zlib.compress(b"\0"))+photo[-12:],
             photo[:16]+bytes([255])*8+photo[24:], bytes((12 << 20)+1)]:
    reject_photo(blob)
reject_photo(b"\xff\xd8\xff\xc2\0\x11"+bytes(15)+b"\xff\xd9", True)
for phase, revision in [("incoming", 2), ("staged", 2), ("published", 3)]:
    root = temp / ("v3-" + phase)
    run("--recovery", root, "install", v2)
    run("--recovery", root, phase, v3, status=42)
    assert run("--recovery", root, "read").strip() == str(revision)
    run("--recovery", root, "install", v3)
    base = root / "CirrusCollections/multi-nsf"
    image = next(base.glob("*/console"))
    image.unlink()
    assert run("--recovery", root, "read").strip() == "3"
    run("--recovery", root, "install", v3)
    assert next(base.glob("*/console")).read_bytes() == photo
print("Pinned v3 import, repair, upgrade and adversarial artwork checks passed")
