# M5B · Hierarchical music library

## iPhone acceptance for 0.5.7

Update the existing **Owner** TestFlight installation in place. Keep the app and its data installed. Match the build number to the milestone PR.

1. Open the installed NES collection. Confirm the **Search games** field is visible and filters as you type a partial title. Try a variant with different case, an accent or punctuation, then an unmatched title and clear the field. Scroll the restored list, and check that Library-root **Search music** still finds music.
2. Open a single-soundtrack game both from the game list and from search. Each tap should open the track list with the soundtrack title, and Back should return to the collection. Open a multi-soundtrack game and check that it still offers its ordered soundtrack choices. The public [hierarchy-r1](../ios/Tests/Packages/hierarchy-r1.cirruspack?raw=true) fixture has Amber Harbor (one) and Zéphyr Atlas (two) if needed.
3. On an NES soundtrack with an authored playlist, check **Play music** and Up Next, then play an individual native selection or effect from **All native tracks**. Confirm a pre-existing favorite still resolves and that Shuffle and Repeat retain their settings. Check the collection is still present after relaunch in Airplane Mode.

Reply with the TestFlight build number and observations from the iPhone. Use the existing collection for this acceptance check. It does not require replacing it with a new package revision.

## iPhone acceptance for 0.5.1

Update over the existing app in the **Owner** TestFlight group. Match the build number to the milestone PR. Download [hierarchy-r1](../ios/Tests/Packages/hierarchy-r1.cirruspack?raw=true), [hierarchy-r2](../ios/Tests/Packages/hierarchy-r2.cirruspack?raw=true) and [signal-grid](../ios/Tests/Packages/signal-grid.cirruspack?raw=true) to Files. Import r1 and Signal Grid with **+** in Library. Keep r2 for step 3.

1. Browse **listening-atlas → Zéphyr Atlas → Atlas Suite**. Check that Zéphyr Atlas precedes Amber Harbor, Atlas Suite precedes Bonus Tones, and Café Beacon Low precedes Beacon High. From the Library root, try `listening-atlas`, `zephyr`, `atlas suite` and `cafe`. Open a search result and play the low tone. Check that your prior music is accessible under **Individual Imports**.
2. Add **Beacon High** and one **Individual Imports** track to Up Next. Try **Play Next** and listen for the higher tone. Check the exact track title and soundtrack in Playback and the lock-screen title. Pause from the lock screen, check the paused row in the Library, then tap it to resume. Remove a queue entry with a swipe and verify the badge.
3. Play an Atlas track, queue another Atlas track and a non-Atlas track, then import r2. Check that Atlas stops, its old queue entries disappear, and the non-Atlas entry remains. Reopen Atlas and check the changed game, soundtrack and track order, the **Atlas Suite (revised)** title, and the original two pitches. Remove Atlas while playing it again. Verify that its search results and lock-screen selection clear.
4. In Airplane Mode after relaunch, open **signal-grid → Sector 64 → Relay 64.3**. Search `signal`, then `signal 01.1.01`. Check scrolling and drill-down for visible delays, play a result, and verify that individual music still plays. With VoiceOver or larger text, check the search context, track status, and distinct Play and Add to Queue buttons.

Reply with the exact build number, iPhone model and iOS version, and any failures or delays. The PR tracks the device result and the App Store Connect processing check.

## Catalog and playback

The v1 manifest identifies a collection with `collection_id` and has display titles for its games, soundtracks and tracks. Those arrays remain in manifest order. Navigation and track search results use collection-scoped IDs. A displayed route resolves against the current installed catalog, including when titles or order change. Search folds case, accents and character width and shows the parent path for packages. Individual recording titles, filenames, artists, rights metadata and formats remain searchable.

Catalog lookups and search entries are built on the library worker after storage changes. Browsing reads the ordered arrays and resolves IDs through dictionaries. Search scans the precomputed fields without opening media. Each track action resolves against the current catalog. On committed replacement, repair or removal, the playback worker stops an affected selection and drops that collection's old queue and history entries. A rejected import leaves the installed generation and its playback references intact. System Now Playing uses the manifest's track and soundtrack titles for packaged tracks and clears its metadata when playback stops.

In 0.5.7, collection search scans precomputed game titles for that collection in manifest order. It applies the existing case, accent and width folding, treats apostrophes as optional and normalizes other punctuation and spaces to word separators. Browsing and game search open the same stable game route. The current collection revision determines whether that route shows tracks or soundtrack choices. The visible track list and its actions are shared with explicit soundtrack routes.

All three packs are reproducible with `python3 tests/package_fixtures.py` and use the original redistributable two-subsong NSF from [tests/fixture.py](../tests/fixture.py). The larger pack has 64 games, 192 soundtracks and 3,072 tracks that reference one audible payload. A Linux render of the two subsongs measured 440 and 881 positive-going sample crossings in one second. The app-hosted test checks curated order, accented search, revision identity and reports catalog timings. An optimized Swift 6.2.4 Linux run using the production catalog, ZIP parser, manifest and collection store measured median / p95 of 9.28 / 11.63 ms to index Atlas and Signal Grid, 1.88 / 2.56 ms for a broad query, 2.22 / 3.20 ms for an exact-title query, and about 0.1 µs per game and soundtrack lookup pair. These timings cover in-memory operations and use the portable native music inspector. The iPhone checklist covers SwiftUI rendering and interaction.

## TestFlight encryption assessment

The iOS app imports local files, stores metadata and media in Application Support, and synthesizes audio. CryptoKit's `SHA256.hash` creates content identities and verifies file integrity. This is one-way hashing. The package reader accepts stored, unencrypted ZIP entries. Its system zlib call computes CRC-32. The app has no network client, encrypted archive support, or app-managed data encryption.

The Xcode app links the static Cirrus adapter and pinned Game Music Emu 0.6.5 at `9e23d10f9fd2a6a2f33b10912dd8dc7153258995`, Apple's C++ runtime and system zlib, and Apple SDK frameworks. The CMake build enables NSF, SPC and VGM (GENS YM2612), and disables GME's zlib path. Review of the enabled emulator sources, CMake linkage and portable native archive references found no encryption code or dependency. Signing and Apple's upload authentication run on the delivery host. They are outside the shipped app.

This inventory supports Boolean `ITSAppUsesNonExemptEncryption = false` under Apple's App Store Connect guidance. The common archive script checks the key in the built Release app with a Boolean type constraint, including on the unsigned device archive in PR CI and the archive used for TestFlight. [Apple export compliance guidance](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations) · [Info.plist key](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)

After Apple processes the owner-only build, record its version and build number in the PR and verify in **App Store Connect → TestFlight** that the build can be assigned to **Owner** without the **App Encryption Documentation** dialog or a **Missing Compliance** state. Record the observation before marking the backlog item complete. A continued prompt or a dependency change that affects the assessment requires investigation before delivery proceeds.
