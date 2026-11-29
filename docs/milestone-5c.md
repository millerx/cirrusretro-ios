# M5C · Track duration and playback policies

## Physical acceptance for 0.5.2

Update the existing installation from the Owner TestFlight group. Match the build number to the delivery PR. Download the three small original fixtures to Files and import them with **+** in Library. If one is already installed, use its existing recording. [One-second PSG](../ios/Tests/Timing/finite.vgm?raw=true) · [Two-note loop](../ios/Tests/Timing/loop-cue.vgm?raw=true) · [Pulse pair NSF](../ios/Tests/Timing/unknown.nsf?raw=true)

1. Play the two-note loop with the PSG and a Pulse pair subsong queued behind it. The loop has a one-second low intro, then a higher two-note phrase twice, then the phrase continues through a five-second fade. Playback shows 0:08 total. Listen for the one-second PSG at full level and a single transition to the selected NSF pitch. The NSF shows 3:05 total.
2. Repeat with the screen locked. Check the elapsed time, duration, title and sound on both sides of a transition. Pause mid-fade from the Lock Screen, wait, resume, and listen for the rest of the same fade. Try a Siri interruption and headphone disconnection. Confirm paused time holds and resumes from the same point.
3. During the loop fade, replace it with a track from an existing v1 collection. Keep a different track in Up Next. Verify the new title, duration and pitch, and that the previous track's end cannot skip the replacement. Try the reverse direction with a packaged track queued after the PSG.
4. For the full fallback check, leave Pulse pair playing for 3:05. Listen for a steady tone until 3:00 and a smooth fade to silence. With an empty queue, elapsed reaches total and playback stops. Press Play to restart at zero.

Report the exact build, iPhone model, iOS and any audio or timing discrepancy on the milestone PR. The tones are reproducible with `python3 tests/timing_fixtures.py`. Their generators grant permission to use and redistribute the original signals and rendered audio. [NSF generator](../tests/fixture.py) · [VGM generator](../tests/format_fixtures.py)

## Timing evidence and policy

The pinned GME 0.6.5 C interface exposes length, intro, loop, fade and play length in milliseconds. Its play length can be a computed two-loop estimate or a synthesized 150,000 ms. The Player never uses that estimate. GME silence detection and automatic playback limits stay disabled. [GME implementation](https://github.com/libgme/game-music-emu/blob/9e23d10f9fd2a6a2f33b10912dd8dc7153258995/gme/gme.cpp#L361-L367)

| Source | Evidence and result |
| --- | --- |
| Finite VGM | The validated command stream counts 44,100 Hz waits through END. The Player uses that exact frame, including when header sample totals are missing or disagree. |
| Looping VGM | The validated backward edge identifies the intro and one complete loop in frames. The Player renders the intro and two laps at full level, then five seconds of continuing audio with a linear fade. |
| SPC | For a present fixed ID666 tag with an ASCII MM/DD/YYYY dump date confirming the text layout, a positive seconds field and valid fade field define an authored endpoint. An empty fade means zero. The Player honors the tagged fade in milliseconds. Ambiguous text/binary fields and optional extended tags have no timing authority in this release. GME's heuristic decoder can interpret ambiguous bytes as a duration. |
| NSF v1 and unknown timing | Each subsong gets 180 seconds at full level, followed by five seconds fading. |

The per-track native timing query preserves the raw render API and its one-hour ceiling. Every plan fits its decoder allowance, including unusually long VGM streams. The producer applies gain to each stereo frame before writing into the existing bounded ring. Transport, fades and automatic advancement use that selection's frame counts. Underrun silence contributes zero elapsed frames. Pause retains the graph and unread audio. Completion requires the entire plan to be rendered and consumed. Replacing a track discards its graph, and a timer for a retired output cannot finish another selection. Playback and system Now Playing use the same progress snapshots. The progress label updates once per consumed second plus transport and selection changes.

## Curated timing compatibility

Both individual imports and package tracks resolve timing on the selected native subsong. The v1 closed manifest and stored library metadata need no change. For a future contract, coordinate a new manifest version with Builder, retaining support for v1 imports and explicit version rejection by older Players. Propose optional timing scoped to the stable collection track ID, binding its payload and subsong at each revision. Specify units and rounding, distinguish a positive finite endpoint from a nonnegative intro plus positive loop length, and define whether an authored fade is included in a finite endpoint. Validate bounds, mutually exclusive fields and decoder capabilities before passing curated evidence to the resolver. An absent field falls through to reliable source timing and finally the Player defaults.
