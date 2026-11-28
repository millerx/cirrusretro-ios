# M5A · Package import and validation

## iPhone acceptance for 0.5.0

Update over the existing installation in the Owner TestFlight group. Check the build number against the delivery PR. Note one individual recording you already play. In Safari, download the following small files to Files (touch and hold each link and choose **Download Linked File**). Use the + in the Player's Library to select each file. The source repository contains the exact bytes used by the simulator tests.

1. Import [pitch-r1.cirruspack](../ios/Tests/Packages/pitch-r1.cirruspack?raw=true). Open **pitch-pair · r1 → Listening lab → Test tones** (the game is a section heading). Play **Low** and **High** in turn. The second tone sounds one octave higher. The subsong labels are 1 and 2. Import the same file again and check “Already in Library”.
2. Import [chip-pair.cirruspack](../ios/Tests/Packages/chip-pair.cirruspack?raw=true). Play **BRR pulse** and **One-second PSG**. Stop the sustained tone before switching. Check that your original individual recording still plays.
3. Import [pitch-r2.cirruspack](../ios/Tests/Packages/pitch-r2.cirruspack?raw=true). The collection now shows r2, with **High** first and **Low** second. Each should keep its original pitch despite the new order and filename.
4. Import [pitch-conflict.cirruspack](../ios/Tests/Packages/pitch-conflict.cirruspack?raw=true), then [pitch-bad-checksum.cirruspack](../ios/Tests/Packages/pitch-bad-checksum.cirruspack?raw=true), then the original r1. Each should report a failure. Reopen the app in Airplane Mode. Check r2, its pitches and the other collection.
5. While r2 is playing, use **Remove Collection** in its detail screen and confirm. Its audio stops. Verify chip-pair and your individual recording still play. Reply with the exact version/build and whether these checks passed. The PR stays open for this result.

## Contract and fixtures

Builder revision **0a8ddadf7d571043f8c824a7a3bd1daf558327e3** supplies the [specification](https://github.com/millerx/cirrusretro-builder/blob/0a8ddadf7d571043f8c824a7a3bd1daf558327e3/docs/cirruspack-v1.md), [schema](https://github.com/millerx/cirrusretro-builder/blob/0a8ddadf7d571043f8c824a7a3bd1daf558327e3/schema/manifest-v1.json) and [CC0 reference archives](https://github.com/millerx/cirrusretro-builder/tree/0a8ddadf7d571043f8c824a7a3bd1daf558327e3/examples). The two original silent archives in ios/Tests/Packages are byte-identical copies. PackageTests pins their SHA-256 values.

Run `python3 tests/package_fixtures.py` to reproduce the five listening and rejection samples. The authors of tests/fixture.py and tests/format_fixtures.py permit reuse, modification and redistribution of their original generated tones and audio. The VGM sample uses the existing PSG signal in a v1.00 envelope. These fixtures contain no commercial recordings. System zlib provides only CRC-32. Player reads stored entries directly and uses its existing decoder.

## Persistence and interoperability decisions

Individual imports retain the MusicLibrary directory and content-based IDs. Collections live in a sibling CirrusCollections directory in Application Support. A single library queue validates the bounded archive, closed manifest grammar, hashes, native payloads and every reference before staging verified media under an app-generated generation UUID. A single atomic current.json replacement publishes the ordered manifest, metadata, generation and retired IDs. Directory enumeration reclaims unreferenced generations after interruption. Removal renames the collection out of the visible namespace before cleanup. No database migration is necessary at v1 scale.

Game, soundtrack and track identity is scoped by collection ID. Known retired IDs and changes of entity kind are rejected across installed revisions. The curator is responsible for detecting reuse between revisions the Player never saw or reuse of an active ID for a different entity of the same kind. Explicit removal forgets the collection's local history. Same-revision comparison uses decoded catalog contents including ordered track lists and a path-sorted inventory. ZIP packaging details do not affect duplicate detection. Reimporting the same revision repairs missing or altered installed media atomically. Stale or conflicting revisions leave the installed generation intact. Replacing or removing a collection retires playback and queue/history references to its former generation.

The v1 ceilings are 32 MiB per archive and aggregate member data, 256 members including the manifest, 1 MiB manifest, 128 KiB directory and 8 MiB per payload. A full console may exceed several limits. Current packs can use independently curated collection IDs. A shared console identity, segmented updates, revised bounds, richer timing or attribution fields need explicit cross-project decisions before a new contract. The Player cannot authenticate curator ownership or infer a region from a filename.
