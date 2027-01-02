# Player 0.5.11 artwork

Based on Player 0.5.10, commit `475cb53a76f1eb594962c5d53fd43fe37f301565`. [Builder 0.6.1](https://github.com/millerx/cirrusretro-builder/tree/488a9084fea11df249d527d49e7f3842d8b3364a) at `488a9084fea11df249d527d49e7f3842d8b3364a` supplies the [v3 contract](https://github.com/millerx/cirrusretro-builder/blob/488a9084fea11df249d527d49e7f3842d8b3364a/docs/cirruspack-v3.md), [schema](https://github.com/millerx/cirrusretro-builder/blob/488a9084fea11df249d527d49e7f3842d8b3364a/schema/manifest-v3.json), [Player handoff](https://github.com/millerx/cirrusretro-builder/blob/488a9084fea11df249d527d49e7f3842d8b3364a/docs/artwork-player.md), [provider assessment](https://github.com/millerx/cirrusretro-builder/blob/488a9084fea11df249d527d49e7f3842d8b3364a/docs/artwork-providers.md) and [photo notices](https://github.com/millerx/cirrusretro-builder/blob/488a9084fea11df249d527d49e7f3842d8b3364a/resources/artwork/ATTRIBUTION.md).

## Boundaries

- Eight public v3 archives and the synthetic directory index in ios/Tests/Packages are copied verbatim from the pinned examples. [SHA-256 list](../tests/package-import/builder-v3.sha256). Original CC0 Builder music and checkerboard. No console originals, remote thumbnails, private music or real index data are bundled. The synthetic listing digest and reserved JPEG are blocked at the live transport.
- The v3 envelope adds one possible image. All v1/v2 limits are reapplied. CRC, SHA, closed grammar, provenance, PNG pass lengths, JPEG entropy and a stripped ImageIO thumbnail are verified before immutable generation publication. The image has its own file. Catalog reconstruction and audio access never depend on that file. Reimporting the identical revision can restore it. Recording identity and native timing remain separate from artwork. If every position survives unchanged, the current row also follows the playing selection.
- Opt in from the photo button in Library only for the owner's private, noncommercial identification use in the US. Withdraw access there when outside this scope. There is no location tracking. Inspect Artwork credits in the collection for original labels, terms and index evidence. Evan-Amos's SNES photo uses CC BY-SA 3.0 and the NES and Genesis photos use public domain terms. See the pinned notices before any redistribution. Credit Libretro Thumbnails and No-Intro where applicable. Cover rights remain with their respective owners. No redistribution or implied endorsement. [Libretro documents on-demand downloads](https://docs.libretro.com/guides/roms-playlists-thumbnails/#thumbnails). Reassess on terms changes or objections.
- Opening a game’s track page in an active scene is the only way to request its cover. Game lists, search results and soundtrack pickers are text-only and never read cached covers. A game with multiple soundtracks uses the same mapping on each track page, including when opened from search. Remote display starts disabled. All DNS results must pass conservative [IPv4](https://www.iana.org/assignments/iana-ipv4-special-registry/iana-ipv4-special-registry.xhtml) and [IPv6](https://www.iana.org/assignments/iana-ipv6-special-registry/iana-ipv6-special-registry.xhtml) checks. The direct numeric socket checks its actual peer before OS TLS and hostname trust evaluation. No URL loader, proxy fallback, cookies, alternate hosts or redirects. A mixed result, translation prefix, unavailable trust evidence or failure yields a placeholder. Some IPv6-only networks may consequently lack art.
- Apple deprecates Secure Transport. We use it for OS TLS 1.2 over the already checked descriptor since Network.framework's proxy preference permits fallback. Reject trust failures and disable network certificate fetches. Revisit if Apple removes support. No third-party library or new cryptographic implementation. Retain the existing export setting on the [OS-supplied encryption basis](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations). Review before sharing.
- A private, backup-excluded Caches directory holds only re-encoded thumbnails and [HTTP reuse metadata](https://www.rfc-editor.org/rfc/rfc9111.html#section-4), keyed by policy and canonical URL digest. No backup, sharing, export, zoom or gallery. Cache eviction uses disk allocation and decoded row bytes. Clearing the cache leaves the embedded originals and music intact. The actor owns observers, retries and cache state. A separate serial decoder serves both import and display. No callbacks touch the audio graph.

## Provider authorization and retention

Build 28 rejects track-open. Update Player before importing the private NES successor. The owner's assignments were checked offline against the complete manifest, music and listening order. Player compares a domain-separated SHA-256 commitment over the exact manifest digest on publication and reload. A package name, revision or provider declaration cannot authorize a request. A changed manifest requires independent offline verification and a new pin. Do not publish the inputs or transfer them to CI.

The Library photo button has separate switches. Zophar’s Domain requires a verified NES collection and a local grant for that installed generation. Backups cannot transfer the grant. Replacing the generation or losing the local cache marker requires renewed opt-in. Turn off access to revoke consent, cancel work and purge that provider’s thumbnails. Stop access on explicit denial. Withdraw access on any provider objection or change in scope. The assessment applies to one private US installation only.

For both providers, a game or soundtrack activation that leads to tracks creates one non-restorable, single-use permission bound to the request and configuration. At most one Zophar GET can follow, with no retry. Scrolling, section changes, app activation and resuming playback cannot issue a new permission. At most one Zophar transfer runs within the global limit of three. The existing Libretro profile keeps its own consent, PNG validation, cache namespace and single transient retry. Cooldowns and negative results are isolated. Neither provider can substitute for the other. Offline-only, test-only and synthetic references never use live DNS or HTTP.

Profiles fix DNS, verified peer, SNI, certificate name, Host, path, Accept and decoder. Enforce 15 seconds, 4 MiB streamed, 3,072 per axis, 8 million pixels and a single decode. Require baseline JPEG with bounded metadata and exact end-of-image for track-open. Discard source bytes after downsampling. Keep only private PNG renditions up to 512 pixels on the long edge, with 128 MiB disk and 32 MiB decoded LRU limits.

Honor stricter HTTP rules first. With no explicit lifetime or restrictive directives, only Zophar may use 10% of a positive Date minus Last-Modified interval. Deduct response age, cap freshness at 30 days and validate on the next permitted opening when stale. A matching conditional 304 can renew a retained image. Offline or error reuse requires permission under the stored response policy. At 30 days from retrieval or successful validation, discard Zophar images and validators even offline. Local cleanup runs at expiry, on access, on activation and after relaunch. It never initiates downloads.

## Remote JPEG compatibility and Builder handoff

Build 29 inherited the console JPEG marker allowlist from the pinned handoff. Two owner-authorized diagnostic GETs reproduced the same rejection at a 57-byte JPEG comment following APP0. Both were HTTP 200 with JPEG media type, baseline SOF0 and a single complete scan ending at EOI. Both passed the existing entropy and thumbnail checks after metadata removal. No provider images, comment contents or private paths are retained.

**Targeted amendment for Builder.** In the track-open section of \`docs/cirruspack-v3.md\` and Request and display in \`docs/artwork-player.md\`, permit COM (\`FF FE\`) before SOS for remote track-open images only. Require a two-byte segment length of at least two within the remaining stream. Count the segment against 4,096 and its payload against the combined 512 KiB APP and COM budget. Skip those bytes by length before ImageIO. Never interpret, log, cache or display comment contents. Preserve the exact scan, entropy, dimensions, transfer and EOI requirements. Keep the console marker list unchanged. No schema, binding, package revision or consent change is needed. This clarification is pending upstream at the pinned revision.

The original CC0 [comment study](../ios/Tests/Packages/comment-study.jpg) recreates the frame size, 4:2:0 sampling, segment order and comment length with artificial pixels and opaque payload. Regenerate with \`python3 tests/package-import/make-comment-study.py\` using local cjpeg 3.1.1. No generator dependency ships. Its SHA-256 is \`660cba62dcaede5225cb1719af5e955a6a98dc36e1b04c8d68fd3e9e6c345bbd\`. The old validator rejected it. The corrected arm64 Mac probe produced 446 × 512 pixels, 917,504 decoded bytes and 15,335,424 bytes peak RSS. Tests check equivalence with the uncommented control, malformed lengths, aggregate and segment limits, truncation, multiple images and console rejection.

## Missing covers

A filename listed in a package and the provider index can still return HTTP 404. The track page shows a local explanation for missing mappings, offline references, network and validation failures, and provider responses. A retry time indicates when reopening the page can request the image again. There is no scheduled download or guarantee of availability then.

During a local cooldown the service keeps the original validation stage and cause in memory under the scoped key. Returning to an existing page or reopening it shows the same reason and deadline. An elapsed deadline never schedules a request. HTTP rate limiting and provider unavailability pause only the affected host. If response policy forbids reuse of a status, the app can still explain that a local retry delay followed an HTTP failure.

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
3. Check that Zophar starts off even when Libretro was enabled. Enable it for the verified NES installation. Keep game lists text-only. Open a prior CDN miss and a working control, then switch sections and return to the list. Reopen the tracks offline to check cache reuse. Also try a multi-soundtrack game and a direct soundtrack search. Clear the cache and recheck offline. Turn downloads off and verify photos and audio remain usable. Historical offline references and synthetic examples always show placeholders.
4. Record build, device, OS, responsiveness, memory observations and any audio interruptions. Physical acceptance requires the owner's explicit report.
