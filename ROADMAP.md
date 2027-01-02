# Roadmap

The primary objective is personal installation and ongoing use on the owner's iPhone. Limited sharing with a friend through TestFlight is optional. Public App Store release and monetization are out of scope. Prefer a sustainable remote signing and installation workflow; account for provisioning and beta expiration. Public source visibility does not waive dependency licenses; review obligations for any binary sharing, including TestFlight.

## Milestone versions and iPhone acceptance

| Milestone | App version |
| --- | --- |
| 3A · Additional music formats | 0.3.0 |
| 3B · Music library | 0.3.1 |
| 3C · Native music experience | 0.3.2 |
| 4 · Sustainable personal-use release | 0.4.0 |
| Maintenance · iOS 26 minimum | 0.4.1 |
| 5A · Package import and validation | 0.5.0 |
| 5B · Hierarchical music library | 0.5.1 |
| 5C · Track duration and playback policies | 0.5.2 |
| 5D · Shuffle, repeat and favorites | 0.5.3 |
| Maintenance · Media and seeking | 0.5.4 |
| 5E · NES playback compatibility | 0.5.5 |
| 5F · Cirruspack v2 import | 0.5.6 |
| Maintenance · Library usability | 0.5.7 |
| Maintenance · Console display names | 0.5.8 |
| Maintenance · Feature simplification (complete) | 0.5.9 |
| Maintenance · Playback simplification (complete) | 0.5.10 |
| Artwork support (complete) | 0.5.11 |
| M6A · Visual identity | 0.6.0 |
| M6B · System game list | 0.6.1 |
| M6C · Game track list | 0.6.2 |

Each personal TestFlight delivery gets a fresh build number, including deliveries for the same app version. For each major milestone, deliver the reviewed and tested feature revision to the owner's iPhone before merge. The owner verifies that build on the device and explicitly confirms acceptance. Agents may then merge under AGENTS.md without separate approval. Agents may also approve eligible protected owner-testflight deployments.

## 1. Feasibility and portable NSF prototype (complete)
- Audit upstream engines, dependency versions, licenses and native portability; document potential distribution constraints.
- Define a small C API for loading, metadata, track selection, rendering PCM and cleanup.
- Build a command-line NSF-to-WAV prototype on Linux with a documented reproducible build.
- Test with redistributable fixtures; validate WAV headers, sample count, non-silent output, deterministic reference output where feasible and malformed input handling.
- Document ARM64 iOS build approach, unresolved risks and exact test results.
- Acceptance: successful clean build and automated tests; audible WAV output from a lawful fixture; provenance and licensing documented. No SwiftUI work yet.

Milestone 1 merged via PR #1. Independent review and Linux CI passed; subjective listening and Apple SDK/device validation remain deferred.

## 1.5. Autonomous development workflow (complete)
- Evaluate supported subscription-backed Codex and GitHub orchestration; no paid API or extra credits.
- Prefer existing Linux CI and GitHub PR comments. Establish bounded two-pass independent review and fix handoffs, commit-SHA verification, final CI and owner approval.
- Document supported triggers, quota handling, security boundaries, exception escalation and any unavoidable manual steps.
- Acceptance: demonstrate a safe, low-overhead workflow where feasible; otherwise document the minimal manual fallback. Do not build a bespoke orchestration platform or start native iOS work in this milestone.

## 2. Native iOS playback (complete)
- Package the core for iOS device and simulator; create a minimal SwiftUI player and Files import.
- Integrate AVAudioEngine and bounded buffering; test start, pause, stop, track selection and errors.
- Acceptance: hosted macOS build and simulator tests pass; physical iPhone playback verified by owner.

Owner reports successful TestFlight installation and playback of two tracks from a sample NSF on physical iPhone (version 0.2, build 2 delivered). Milestone 2 merged.

## 3. Music player MVP

### 3A. Additional music formats (complete)
- Add SPC first, then VGM, using the existing GME engine where licensing and feasibility permit. Audit enabled components separately; prefer permissive or LGPL components when comparable, but permit GPL components for private use when technically advantageous, subject to AGENTS.md and separate external-sharing review.
- Generalize the portable interface and format detection as needed while preserving NSF compatibility, bounded rendering, ownership and error recovery.
- Extend iPhone Files import and playback to supported formats. Use lawful fixtures, portable regression tests, hosted iPhone builds and simulator tests.
- Acceptance: independent two-pass review, green CI, owner TestFlight playback of SPC and VGM on iPhone with NSF regression smoke test.

Milestone 3A merged via PR #4; owner reports completion. Independent review and hosted CI passed. App version 0.3.0.

### 3B. Music library (complete)
- Persistent offline collection, multiple-file import, metadata, browsing and playback queue; iPhone layouts only.

Milestone 3B merged via PR #5. Owner physical iPhone acceptance passed on 0.3.1 build 5; final targeted review and hosted Linux and iPhone CI passed.

### 3C. Native music experience (complete)
- Background playback, lock-screen controls, interruption and route handling.
- Acceptance: stable offline and background playback on iPhone.

Milestone 3C merged via PR #6; owner confirmed full physical iPhone acceptance on TestFlight 0.3.2 (6). Hosted Linux and 13 app-hosted iPhone tests passed. MVP complete.

## 4. Sustainable personal-use release (complete)
- Establish sustainable owner-only TestFlight renewal using existing protected delivery infrastructure; document expiration and credential renewal, recovery and minimal owner actions. Evaluate battery, memory, audio fidelity and accessibility with measurable checks; preserve library data and playback behavior. Optional external sharing remains deferred unless separately authorized.
- Review licensing, attribution and naming before any external binary sharing; public App Store release is not planned.
- Acceptance: reviewed 0.4.0 personal TestFlight delivery, green CI, owner iPhone regression acceptance, documented sustainable renewal and recovery. Additional formats, playlists, channel controls and visualizations remain post-MVP backlog.

Owner reports Milestone 4 complete.

## Maintenance release 0.4.1
- Retain iOS 27 SDK and working hosted toolchain; raise minimum deployment target to iOS 26.0 with owner approval. Owner device runs iOS 27.
- Prefer current major iOS generation and its predecessor as a planning baseline, reassessed annually; do not automatically raise deployment target without owner approval.
- Verify archive SDK and minimum OS, remove only straightforward obsolete compatibility paths, preserve library and playback, run normal review/CI and owner TestFlight acceptance before merge.

## Maintenance and deferred work
See [BACKLOG.md](BACKLOG.md) for maintenance deadlines, deferred work and follow-up verification.

## 5. Packaged music library

| Milestone | App version | Scope and acceptance |
| --- | --- | --- |
| M5A · Package import and validation (complete) | 0.5.0 | Import v1 packages from Files, validate every member, commit offline revisions atomically, preserve identities, play mapped subsongs and remove collections. Use the pinned Builder examples and the [physical acceptance procedure](docs/milestone-5a.md). |
| M5B · Hierarchical music library (complete) | 0.5.1 | Browse the ordered collection hierarchy, search package entities and individual imports, and use existing playback and queue operations. The export assessment and Release archive check are documented with the [physical acceptance checklist](docs/milestone-5b.md). Owner confirms milestone complete and encryption questionnaire no longer appears. |
| M5C · Track duration and playback policies (complete) | 0.5.2 | Prefer curated timing when available, then reliable emulator metadata, then fallback. Known loops: intro plus two loops followed by 5-second fade. Finite tracks: natural end. Unknown: 180 seconds followed by 5-second fade. Advance queue automatically; show elapsed and planned total duration. Preserve v1 compatibility; coordinate any future curated timing contract with Builder. Owner accepted TestFlight 0.5.2 (14) on iPhone and [PR #12](https://github.com/millerx/cirrusretro-ios/pull/12) merged. See the [iPhone checks and timing evidence](docs/milestone-5c.md). |
| M5D · Shuffle, repeat and favorites (complete) | 0.5.3 | Shuffle the active queue, add Off, All and One repeat modes, and play or queue tracks from Favorites. Owner accepted 0.5.3 (15) on iPhone and [PR #13](https://github.com/millerx/cirrusretro-ios/pull/13) merged. |
| Maintenance · Media and seeking | 0.5.4 | Restore system media controls across Stop and Play. Scrub in the app, Control Center and Lock Screen. Verify each enabled profile with [original fixtures and iPhone checks](docs/media-seeking.md). |
| M5E · NES playback compatibility (complete) | 0.5.5 | Native NSF and NSFe individual playback, native subsong identity, expansion audio, track timing and private compatibility checks. The owner [accepted TestFlight build 20 on iPhone](https://github.com/millerx/cirrusretro-ios/pull/17#issuecomment-7466135794) and [PR #17](https://github.com/millerx/cirrusretro-ios/pull/17) merged. See the [supported profiles](docs/nes-compatibility.md) and [remaining subsong issues](docs/nes-playback-issues-0.5.5.md). Package v2 integration is deferred. |
| M5F · Cirruspack v2 import (complete) | 0.5.6 | Checked v1 migration, bounded native import, authored music queues and independent native selections. The owner accepted build 21 on iPhone, [PR #19](https://github.com/millerx/cirrusretro-ios/pull/19) merged, and Builder B6D is complete. The owner's NES collection is installed for ongoing use. See the [interoperability results](docs/cirruspack-v2.md). |
| Maintenance · Library usability (complete) | 0.5.7 | Search games within a collection and open tracks directly for single-soundtrack games. The owner confirmed playback and navigation on iPhone. [PR #20](https://github.com/millerx/cirrusretro-ios/pull/20) merged. |
| Maintenance · Console display names (complete) | 0.5.8 | Display console names from Cirruspack v2 metadata throughout the library and search. Keep identifier labels for v1 and append collection IDs when installed collections share a console. Update in place and verify the NES library, favorites, preferences and playback on the owner's iPhone. |
| Maintenance · Feature simplification (complete) | 0.5.9 | Favorites retired from Library and Playback. The owner accepted the in-place upgrade on iPhone and [PR #22](https://github.com/millerx/cirrusretro-ios/pull/22) merged. |
| Maintenance · Playback simplification (complete) | 0.5.10 | Retire custom queues and Up Next. Selecting a track starts a sequence scoped to its soundtrack’s Music or Everything section. Verify in-app and system transport, listening preferences, and an in-place upgrade on the owner’s iPhone. |
| Artwork support | 0.5.11 | [Cirruspack v3](docs/artwork.md), embedded console photos, optional private Libretro and verified NES Zophar track-page thumbnails and offline credits. Verify in-place upgrades, offline playback and privacy controls on iPhone. |
| M6A · Visual identity (complete) | 0.6.0 | Establish the [CirrusRetro design system](docs/ux.md) and apply it to Library. The owner accepted build 32 on iPhone and [PR #26](https://github.com/millerx/cirrusretro-ios/pull/26) merged. |
| M6B · System game list | 0.6.1 | Extend the [design system](docs/ux.md) to System with a fading console photograph, full system name, game search, and compact text-only rows. Verify with synthetic small-screen and accessibility simulator captures. On the owner’s iPhone, confirm the in-place upgrade, search, direct track navigation for single-soundtrack games, and playback. The owner accepted build 34 and [PR #27](https://github.com/millerx/cirrusretro-ios/pull/27) merged. |
| M6C · Game track list | 0.6.2 | Extend the [design system](docs/ux.md) to Game with a fixed-height cover, full game title, section controls, and compact track rows that show available metadata and the active position. Verify the compact and accessibility simulator captures, then confirm in-place upgrade, artwork states, VoiceOver and section playback on the owner’s iPhone. Now Playing design remains deferred. |
