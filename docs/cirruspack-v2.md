# Player 0.5.6 · Cirruspack v2

The owner accepted TestFlight build 21 on iPhone and PR #19 merged. Builder B6D is complete, and the owner now has a permanent NES collection installed. Use in-place updates to preserve it. [Physical acceptance record](https://github.com/millerx/cirrusretro-ios/pull/19#issuecomment-7888636656)

The Player imports the B6C single-console collection alongside v1 packages and individual music files. Built against Builder main at `1bdc3fa8beaa52d14ca34b3f500858076b75d2e9`. [Contract](https://github.com/millerx/cirrusretro-builder/blob/1bdc3fa8beaa52d14ca34b3f500858076b75d2e9/docs/cirruspack-v2.md) · [Schema](https://github.com/millerx/cirrusretro-builder/blob/1bdc3fa8beaa52d14ca34b3f500858076b75d2e9/schema/manifest-v2.json) · [Handoff](https://github.com/millerx/cirrusretro-builder/blob/1bdc3fa8beaa52d14ca34b3f500858076b75d2e9/docs/b6c-handoff.md)

The four original CC0 interoperability studies reproduced byte for byte with the pinned [Builder generator](https://github.com/millerx/cirrusretro-builder/blob/1bdc3fa8beaa52d14ca34b3f500858076b75d2e9/examples/generate.py).

| Public fixture | SHA-256 |
| --- | --- |
| multi-nsf.cirruspack | `66d856b674dd5334cb6734049b205756212c4cdb403efa3c80bc3d2cb973bf8b` |
| single-vgm.cirruspack | `5f686234a1bbca30f5c04f8397abefa148e2d281b27d1df306dc864b7ea8c8b2` |
| nes-v2.cirruspack | `c5e29ac8412fcdbd33397ab32683d967adf942eab472ca7a603406806a405825` |
| invalid-required-v2.cirruspack | `f3ddf373330c383c85803489158dfe454058e3c4df2fdedf9f686a2464befb14` |

## Storage and measurements

Files import takes a bounded local snapshot under file coordination. The worker maps the snapshot, checks the classic directory, CRCs, versioned grammar, inventory, native profiles and identity bindings, then stages immutable media, the original manifest and one metadata record per payload hash. The disk check accounts for the snapshot first and then the new generation and block rounding, with an 8 MiB reserve. The filesystem's available capacity already reflects the installed generation. Replacing the small generation pointer commits the revision. Relaunch reads both legacy pointers and the new layout, preserving the selected generation and cleaning abandoned staging. A failed import leaves the previous pointer in place.

On a Mac with the portable Release core in `build`, run `scripts/check-package-import` to exercise the public regression cases and generate a 716-file scale collection from the original two-pitch NSF. Pass local archive paths in revision order to measure other collections. Set `BUILDER_PLAYLISTS` to Builder's local JSON map to check every ordered ID. Use `cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 && cmake --build build` to build the host core.

| ARM64 Mac, warm filesystem | Import | Relaunch and catalog indexing | Process peak RSS | Installed logical / allocated bytes |
| --- | ---: | ---: | ---: | ---: |
| Synthetic 716-file / 20,834-row study | 0.40 s | 0.14 s | 64.0 MiB | 16,961,768 / 19,738,624 |
| Private B6C v1 pilot → v2 candidate | 0.41 s | 0.15 s | 70.5 MiB | 18,225,314 / 22,282,240 |

The pinned Builder accepted the candidate and the pilot migration. All 716 payload hashes matched the original source inventory. The Player rebuilt all 20,834 selections. Every one of the 10,663 default positions matched Builder by stable track ID. The private run exceeded the initial 64 MiB RSS target. These figures cover a command-line process using the Player's storage and catalog code. The iPhone app also hosts SwiftUI and audio. Physical responsiveness, listening and fidelity remain device checks. See the [known decoder failures](nes-playback-issues-0.5.5.md).

## Physical acceptance

1. Update the Owner TestFlight build in place. Import the v1 multi-nsf example, favorite Study 2 and queue it. Import nes-v2, reopen the favorite, and check its title, native selection and queued entry. Reimport v2, then try the older v1 and invalid-required-v2. The installed revision should remain 2. [v1](../ios/Tests/Packages/multi-nsf.cirruspack) · [v2](../ios/Tests/Packages/nes-v2.cirruspack) · [invalid](../ios/Tests/Packages/invalid-required-v2.cirruspack)
2. In the base, MMC5 and Sunsoft studies, use **Play music** with Shuffle and Repeat off. Check positions 2, 1, 2. Use **All native tracks** to select 3 and the effect at 4. Inspect the composer, track author, album attribution and source.
3. Check authored totals of zero, 180.5 s and 6.2 s on native tracks 1–3. Track 1 should advance without audio. Seek forward during playback, back while paused, and into the fade. Check Repeat One, Shuffle, favorites and queue progression. The Builder studies contain silent programs. Use the [audible seek fixtures](media-seeking.md) for listening.
4. Import the private v1 pilot and then the engineering candidate. Browse and search offline after relaunch, play representative base, MMC5, Sunsoft, legacy NSF and ordinary NSF tracks. Check elapsed time, sound, Lock Screen controls and background playback. Also play a v1 VGM, an individual SPC and an individual NSFe. Record any decoder error with **Copy Playback Report**.
5. Report the exact TestFlight build, device and OS, import responsiveness and observed results. Full-collection listening acceptance remains separate.
