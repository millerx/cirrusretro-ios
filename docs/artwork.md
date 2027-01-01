# Player 0.5.11 artwork

Based on Player 0.5.10, commit `475cb53a76f1eb594962c5d53fd43fe37f301565`. [Builder 0.6.1](https://github.com/millerx/cirrusretro-builder/tree/b367a43dfae553d4eee0794d39c086dfbd28acc2) at `b367a43dfae553d4eee0794d39c086dfbd28acc2` supplies the [v3 contract](https://github.com/millerx/cirrusretro-builder/blob/b367a43dfae553d4eee0794d39c086dfbd28acc2/docs/cirruspack-v3.md), [schema](https://github.com/millerx/cirrusretro-builder/blob/b367a43dfae553d4eee0794d39c086dfbd28acc2/schema/manifest-v3.json), [Player handoff](https://github.com/millerx/cirrusretro-builder/blob/b367a43dfae553d4eee0794d39c086dfbd28acc2/docs/artwork-player.md), [provider assessment](https://github.com/millerx/cirrusretro-builder/blob/b367a43dfae553d4eee0794d39c086dfbd28acc2/docs/artwork-providers.md) and [photo notices](https://github.com/millerx/cirrusretro-builder/blob/b367a43dfae553d4eee0794d39c086dfbd28acc2/resources/artwork/ATTRIBUTION.md).

## Boundaries

- Six public v3 archives and the synthetic directory index in ios/Tests/Packages are copied verbatim from the pinned examples. [SHA-256 list](../tests/package-import/builder-v3.sha256). Original CC0 Builder music and checkerboard. No console originals, remote thumbnails, private music or real index data are bundled. The synthetic listing digest is blocked at the live transport.
- The v3 envelope adds one possible image. All v1/v2 limits are reapplied. CRC, SHA, closed grammar, provenance, PNG pass lengths, JPEG entropy and a stripped ImageIO thumbnail are verified before immutable generation publication. The image has its own file. Catalog reconstruction and audio access never depend on that file. Reimporting the identical revision can restore it. Recording identity and native timing remain separate from artwork. If every position survives unchanged, the current row also follows the playing selection.
- Opt in from the photo button in Library only for the owner's private, noncommercial identification use in the US. Withdraw access there when outside this scope. There is no location tracking. Inspect Artwork credits in the collection for original labels, terms and index evidence. Evan-Amos's SNES photo uses CC BY-SA 3.0 and the NES and Genesis photos use public domain terms. See the pinned notices before any redistribution. Credit Libretro Thumbnails and No-Intro where applicable. Cover rights remain with their respective owners. No redistribution or implied endorsement. [Libretro documents on-demand downloads](https://docs.libretro.com/guides/roms-playlists-thumbnails/#thumbnails). Reassess on terms changes or objections.
- Opening a game’s track page in an active scene is the only way to request its cover. Game lists, search results and soundtrack pickers are text-only and never read cached covers. A game with multiple soundtracks uses the same mapping on each track page, including when opened from search. Remote display starts disabled. All DNS results must pass conservative [IPv4](https://www.iana.org/assignments/iana-ipv4-special-registry/iana-ipv4-special-registry.xhtml) and [IPv6](https://www.iana.org/assignments/iana-ipv6-special-registry/iana-ipv6-special-registry.xhtml) checks. The direct numeric socket checks its actual peer before OS TLS and hostname trust evaluation. No URL loader, proxy fallback, cookies, alternate hosts or redirects. A mixed result, translation prefix, unavailable trust evidence or failure yields a placeholder. Some IPv6-only networks may consequently lack art.
- Apple deprecates Secure Transport. We use it for OS TLS 1.2 over the already checked descriptor since Network.framework's proxy preference permits fallback. Reject trust failures and disable network certificate fetches. Revisit if Apple removes support. No third-party library or new cryptographic implementation. Retain the existing export setting on the [OS-supplied encryption basis](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations). Review before sharing.
- A private, backup-excluded Caches directory holds only re-encoded thumbnails and [HTTP reuse metadata](https://www.rfc-editor.org/rfc/rfc9111.html#section-4), keyed by policy and canonical URL digest. No backup, sharing, export, zoom or gallery. Cache eviction uses disk allocation and decoded row bytes. Clearing the cache leaves the embedded originals and music intact. The actor owns observers, retries and cache state. A separate serial decoder serves both import and display. No callbacks touch the audio graph.

## Missing covers

A filename listed in a package and the provider index can still return HTTP 404. The track page shows a local explanation for missing mappings, offline references, network and validation failures, and provider responses. A retry time indicates when reopening the page can request the image again. There is no scheduled download or guarantee of availability then.

A cacheable 404 suppresses that URL in memory for its remaining freshness or the minimum retry delay, whichever is longer. Only describe the earlier 404 while fresh. Clearing downloaded images does not reset retry limits or change the provider’s cache. Other games remain eligible unless the provider requires a wider pause. Never guess another filename, change the canonical encoding, add a cache-busting query or switch hosts.

## Verification

Build the existing native core with `cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build`. On macOS run the following offline.

```sh
scripts/check-package-import
scripts/check-artwork ../cirrusretro-builder/resources/artwork/consoles/*/artwork/*
```

The package probe passed legacy profiles, recovery, malformed artwork, identical repair, direct and chained upgrades, and the 20,834-row scale case. The public upgrades retained 16 native rows and 12 listening positions. The fake clock and mock transport exercised freshness, revalidation, cache limits, denial handling, cancellation, concurrency and retry. Automated tests make no live provider requests. Release-optimized arm64 Mac tests with Swift 6.4.2 measured the following per-process RSS with each original, including the truncation rejection test. Device memory may differ.

| Photo | Thumbnail | Decoded bytes | Peak RSS bytes |
| --- | --- | ---: | ---: |
| NES | 384 × 208 | 319,488 | 38,813,696 |
| SNES | 384 × 199 | 305,664 | 39,469,056 |
| Genesis | 384 × 166 | 254,976 | 18,038,784 |

Hosted CI, review receipts, delivery status and actual device observations belong on the PR.

## Owner iPhone acceptance

1. Back up prior packages. Update in place. Check the existing NES library, preferences and offline playback before an upgrade. Keep rollback archives. Downgrades are rejected.
2. Import the approved v3 successor. Check console aspect ratios, transparency, credits at large type and VoiceOver. Check Music versus Everything, repeated positions, effects, Shuffle, Repeat, seek and background transport during and after relaunch.
3. Check that game lists stay text-only before and after enabling Libretro. Open a mapped game’s tracks, switch sections, and return to the list. Reopen the tracks offline to check cache reuse. Also try a multi-soundtrack game and a direct soundtrack search. Clear the cache and recheck offline. Turn downloads off and verify photos and audio remain usable. Historical offline references and synthetic examples always show placeholders.
4. Record build, device, OS, responsiveness, memory observations and any audio interruptions. Physical acceptance requires the owner's explicit report.
