# M5D · Shuffle, repeat and favorites

## iPhone acceptance for 0.5.3

Update from the Owner group in TestFlight and match the build number in the milestone PR. Use the [M5C timing fixtures](milestone-5c.md#physical-acceptance-for-052) and the [pitch collection revisions](milestone-5a.md#iphone-acceptance-for-050).

1. Start a track and add three distinct tracks to **Up Next**. Turn Shuffle on during playback. Verify the current track keeps its title, elapsed time and sound. Play one queued item, add another and remove one. Turn Shuffle off and check that the remaining entries return to their insertion order. With Shuffle on and Repeat off, listen through short queued tracks in the displayed order and check that playback stops at exhaustion.
2. Set Repeat to One and play the eight-second loop with the one-second PSG queued. Check that the fade completes, the loop starts at zero and the PSG stays queued. Use **Play Next**, then **Play Previous**, including from the Lock Screen. Switch to Repeat All and let a short queue wrap with Shuffle both off and on.
3. Favorite a packaged track and one subsong from Individual Imports using their heart buttons. Open Library → Favorites, play one and add the other to Up Next. Import a compatible revision and confirm that the saved package track still plays. Remove the collection and confirm the unavailable favorite has no Play or Add to Queue action.
4. Set Shuffle and Repeat, relaunch in Airplane Mode and verify both controls and Favorites. Remove a favorite and relaunch again. Try the heart buttons, Shuffle toggle and Repeat picker with VoiceOver. Check background audio, Now Playing metadata and a Library search.

Report the exact version and build, iPhone model, iOS version and any failures on the milestone PR.

## Playback and persistence

While Shuffle is on, a shuffled order sits alongside the queue's insertion order. An explicit duplicate can play after the other distinct tracks have had a turn. Adding an entry inserts it randomly among pending entries. Turning Shuffle off returns unplayed entries to their original relative order. Previous follows actual listening history and returns the track just left to Up Next. A new manual selection starts a repeat cycle with that track and the remaining queue.

Repeat All replays the cycle from its beginning or reshuffles it at the wrap. A shuffled wrap avoids starting on the just-completed track when another identity is available. Removed or unreadable queue entries leave the repeat cycle. Collection replacement, repair and removal retire the old generation from the active selection, pending queue, repeat cycle and history, as in M5B. Repeat One restarts the loaded track after its M5C endpoint. Manual Next and Previous continue to navigate during Repeat One.

The app stores Shuffle, Repeat and Favorites in local preferences. A package favorite uses its collection ID and track ID. An individual import uses the library's existing content identity and zero-based subsong. Favorites resolve against the installed catalog, so compatible revisions can update titles, payloads and subsong mappings. An unavailable favorite remains removable and can resolve again when its content is restored.

App-hosted XCTest covers injected deterministic shuffle choices, queue mutations, real consumed-frame progression through each repeat mode, explicit system transport commands, preference reload and favorite resolution across revisions and missing imports. The existing unsigned Release archive check also verifies the SDK, minimum OS and encryption declaration.
