# Player 0.5.5 · NES playback compatibility

Individual Files imports use the original payload bytes and a zero-based native subsong number for playback, queues and favorites. A soundtrack's licensing status and release region can describe the collection. Neither field filters imports. The minimum OS is iOS 26. The existing v1 package validator continues to require its original payload profiles.

## Playback profiles for Builder

| Input | Player behavior |
| --- | --- |
| NSF v1 | Base NES APU, flat or banked ROM, existing region and callback-rate handling. The legacy NSF-only API and WAV CLI keep their v1 contract. |
| Legacy NSF marker | Individual import also recognizes a nonstandard version byte of 255 with a flat v1-layout program, NTSC region, base audio and zero extension/length bytes. Byte 5 is the file version. There is no published NSF format version 255. This bounded compatibility rule rests on comparison with a v1-header control. The original bytes and recording identity are preserved. |
| Native NSFe | Required INFO, DATA and NEND. INFO specifies ROM load, INIT and PLAY addresses, native count and optional start. NTSC, PAL and dual-region INFO are understood. GME runs dual-region programs in NTSC mode. Nonzero initial BANK selectors use up to 256 4 KiB banks including alignment. An explicit all-zero BANK is unsupported because GME would infer a flat mapping. |
| Base APU | Pulse, triangle, noise and DMC through the pinned NSF backend. |
| NSFe MMC5, mask 0x08 | Base APU plus two MMC5 pulses, ExRAM and multiplier. Playback reports an error if a driver requires MMC5 PCM. |
| NSFe Sunsoft 5B, mask 0x20 | Base APU plus three fixed-volume tone channels and level changes with both generators gated off. Playback reports an error when noise or envelope synthesis is requested on an audible channel. |
| Outside this release | NSF2, other expansion masks or combinations, mandatory extensions such as RATE, and region/mix overrides. SPC and VGM retain their existing profiles. |

The native GME NSFe decoder receives the complete payload. For a flat load the initially visible bytes extend from the load address through 0xFFFF. Extra DATA stays in the ROM store and an explicit guest bank write can map that bank into the CPU window. The bytes do not wrap into RAM. Selecting a page beyond the supplied ROM yields a zero page. An original regression program reads the extra bank and then an absent bank. Five private oversized images were also compared with in-memory controls ending at 0xFFFF.

The core clears GME's embedded playlist before track selection and checks the resulting native count. Library rows follow the first appearance of each native index in plst, then list all omitted subsongs in native order. Repeated positions share one library row. INFO's starting native index remains the default. Selection, seek, media controls and saved identities refer to that same native index. The library reads album credits from auth, native titles from tlbl, and sound-effect flags from psfx. Display fields support up to 255 bytes and use the existing UTF-8 / Latin-1 fallback. An absent label uses the native track number.

Time and fade values are signed little-endian milliseconds indexed by native subsong. Each nonnegative value overrides its own default and rounds to the nearest 44,100 Hz frame. The body defaults to 180 seconds and the fade defaults to 5 seconds. A zero body begins the fade immediately. A zero fade ends at the body boundary. With both zero there is no audio interval. Plans retain the one-hour decoder ceiling. The producer applies the fade once, including after a seek.

The Player links pinned GME 0.6.5. The newly compiled Nsfe_Emu module carries the same LGPL-2.1-or-later notice. The build applies a hash-checked patch to private build copies for native NSFe initialization, bank selection, three NMOS instructions and the expansion profiles. CPU work limits and render warnings remain active. NSFPlay was built separately as a local comparison decoder. No additional emulator library ships in the app. [GME sources and licenses](https://github.com/libgme/game-music-emu/tree/9e23d10f9fd2a6a2f33b10912dd8dc7153258995) · [Player patch](../cmake/gme-player.patch) · [Reference bank mapping](https://github.com/bbbradsmith/nsfplay/blob/6af5406e3325b5507bea1ae1a57c77d5efe5c7f3/xgm/devices/Memory/nes_bank.cpp) · [NSFe fields](https://www.nesdev.org/wiki/NSFe) · [Sunsoft 5B registers](https://www.nesdev.org/wiki/Sunsoft_5B_audio)

## Verification

Run the portable suite on macOS or Linux. The collection check takes a source directory, the compiled probe and a **new private report directory** outside the repository and source tree. It compares native counts/defaults, enumerates every subsong, bounds each process, and records per-track frames, PCM digest, signal peak, plan and errors. The default window is six seconds. Full-plan mode also applies the playback fade and renders to the planned endpoint. The differential controls use memory copies. Only original synthetic signals run in hosted CI.

```sh
scripts/test-portable
scripts/check-nes-collection "$source_dir" build/nes-probe "$private_reports/six-seconds"
scripts/check-nes-collection --full-plan "$source_dir" build/nes-probe "$private_reports/full-plans"
```

The private folder contained 716 music files and 20,834 native subsongs. All files opened and enumerated. The six handoff cases account for 186 native subsongs. All 186 matched their respective address-boundary or version-byte controls over the first six seconds and through their complete Player plans. Across the folder, 20,696 subsongs completed six raw seconds. A separate full-plan sweep completed 20,689 plans, including 331 silent nonempty renders and one authored zero-duration endpoint. Seven files contained 145 native selections that encountered CPU errors or the guest-work limit within the plan. One playlist selection stopped about 1.3 seconds before its endpoint. Two additional files exposed raw decoder errors only beyond their authored endpoints. The owner's private reports identify every affected file, native index and failure. A successful open alone establishes structural compatibility. A completed render can contain silence. Neither measurement establishes original-hardware fidelity.

The independent NSFPlay comparison exercised all 348 native subsongs in the six handoff cases and four expansion files using two-second renders. Synthetic base and expansion-only tracks matched their intended pitches in both decoders. The comparison permits differences in analog mixing, filtering and oscillator phase. Real-device listening remains part of acceptance.

For each new profile the portable seek regression compared output to an independently opened sequential decoder across forwards, rewinds, fade and endpoint. On the development ARM64 Mac, the slowest of nine seeks in each three-second NSFe fixture was about 0.2 ms CPU. The 185-second legacy NSF fixture took about 13 ms. Peak process RSS was about 2.0–2.2 MB. Real soundtrack cost scales with emulated work and seek distance. The hosted app test exercises playing and paused seeks through the production transport. [Fixture generator](../tests/nes_fixtures.py) · [0.5.4 regression policy](media-seeking.md)

## Physical iPhone acceptance

1. Update the existing installation and confirm the version and build. Import the [base NSFe](../ios/Tests/Timing/native.nsfe?raw=true), [MMC5 pair](../ios/Tests/Timing/mmc5.nsfe?raw=true), [5B pair](../ios/Tests/Timing/sunsoft.nsfe?raw=true) and [legacy NSF](../ios/Tests/Timing/legacy.nsf?raw=true) through Files.
2. For each NSFe, play **High**, then **Low**. High is the default and sounds about an octave higher. Low fades at 0:02 and ends at 0:03. Scrub forward while playing, backward while paused, then resume. Check that favorites and the Lock Screen identify the selected subsong. For the legacy NSF check both pitches and the 3:05 plan.
3. Queue a private expansion track and an existing v1 track. Check shuffle, Repeat One, Repeat Off, playback while locked, and one automatic transition. Stop, replay, check the media card and copy the playback report if behavior differs.
4. Try the six private handoff files from the original collection. Report the build number, device, OS, audio route and any missing voice, unexpected silence, incorrect title or timestamp.
