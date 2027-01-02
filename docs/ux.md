# CirrusRetro visual conventions

M6A applies these conventions to the iPhone Library. M6B extends them to System and M6C to Game. The Now Playing treatment describes a later phase.

## Color and type

- Use true black (`#000000`) for the screen and off-white for titles and readable body text. Use muted gray for secondary metadata and inactive explanations.
- Use electric cyan (`#00E5FF`) for actionable glyphs, primary actions, and selection or press outlines. Use restrained violet (`#9470FF`) for secondary accents such as the fallback console glyph. Keep glow local to the waveform mark.
- Use the system font with Dynamic Type. Use a bold large title for the wordmark, semibold headlines for console rows, and semantic body and subheadline styles for content and metadata. Give full names room to wrap and grow.
- Derive the waveform outline from `ios/App/Assets.xcassets/AppIcon.appiconset/Pulse.png`. The Library lockup combines that shape with the CirrusRetro wordmark and exposes a single VoiceOver heading.

## Surfaces and controls

- Use shared spacing of 8, 12, 16 and 24 points. Inset Library rows 16 points from the screen edge and round glass surfaces to 18 points.
- Layer a dark translucent gradient over black with a thin border. Use an opaque surface with Reduce Transparency and stronger borders with Increase Contrast.
- Use a cyan border and tinted fill for pressed or selected glass controls. Persistent selections also need the accessibility selected trait. Keep hit targets at least 44 by 44 points and include the full visible row in the hit region.
- Use a one-direction artwork mask so photographs fade into the adjacent surface. Keep titles on the dark text side. The Library uses embedded console photos when available and a controller glyph when a photo is absent. Decorative images and chevrons are hidden from VoiceOver because the row's name already identifies its destination.
- At accessibility text sizes, move the artwork above the title to give console names the full row width. Let rows grow vertically and keep decorative chevrons small. Stack the brand mark above a single-line wordmark when the horizontal lockup runs out of room. Use native navigation, search, and safe areas.

## Screen conventions

| Screen | Treatment |
| --- | --- |
| Library | CirrusRetro branding above full-width console rows. Show the offline console photograph on the left and the full display name on the right. Keep import, search, Artwork settings and individual imports accessible. Revision and artwork credits remain in collection details. |
| System | Use the embedded console photo at the top and fade its lower edge into black. Show the full system name as a VoiceOver heading below it. Use the violet controller glyph when local artwork is unavailable. Keep native game search and show distinct empty-collection and no-match messages. Place compact text-only rows on black with subtle separators between games, wrapping titles and 44-point minimum touch targets. System browsing uses only local console imagery. Game covers and cover requests are confined to opening tracks under the existing artwork settings. Keep direct opening for single-soundtrack games. |
| Game | Center-crop box art into a 176-point header and fade its lower edge into black. Use the same space for the violet controller fallback while loading, unavailable or disabled. Show the entire game title as a VoiceOver heading and identify the soundtrack for multi-soundtrack games. Use shared glass controls for Music and Everything and a cyan **Play music** button when Music contains tracks. Track rows show authored titles, optional `Composer · Duration` metadata, and a waveform or pause glyph with a selected outline for the active position. |
| Now Playing | Show cover art, track metadata, progress, transport, repeat and shuffle. |

Music and Everything stack at accessibility text sizes. Titles and metadata wrap, and track rows and buttons have at least 44-point touch targets. VoiceOver identifies the selected section and the active row’s transport state. Track durations come from authored NSFe or manifest metadata when present. The playback fallback and fade length do not appear as track durations. The playing marker follows the position in the section that started playback, including repeated positions in Music.

Open **Artwork details** for the provider, loading state, failure reason, retry information and credits when artwork is enabled. The [artwork loading and retention policy](artwork.md) still applies. System, search and soundtrack picker rows remain text-only.

## Simulator captures

With full Xcode and an installed iOS runtime, run the following from the repository root. Use a new output directory outside the checkout. The optional second argument stages existing `.cirruspack` files on a fresh local simulator. Without it, the app-hosted test uses the repository's synthetic packs.

```sh
scripts/capture-library /tmp/cirrus-presentation-m6c \
  "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Cirrus Packs"
```

The script tries compact iPhone models first, starting with iPhone SE (3rd generation), and uses an available iPhone on the selected runtime if those models are incompatible. Set `LIBRARY_SIM_DEVICE` and `LIBRARY_SIM_OS` to select a specific device type and runtime. The test renders Library, System and Game in a viewport at most 375 × 667 points, including on larger simulator models. The script exports default and Accessibility Extra Extra Extra Large screenshots from the test result to `screenshots/` and removes the temporary simulator. The synthetic System captures cover the console-photo and fallback layouts, separators in a multi-game list, plus a long game title and an empty view at the largest text size. The synthetic Game captures show a portrait cover from mock transport, loading, a 404, disabled artwork, Music and Everything, metadata, an active track and long titles at accessibility size. With private packs, the Game captures use the fallback and make no cover requests. Review title wrapping, the crop and fade, selected controls and rows, and safe areas. Keep private pack captures local.

The existing Library presentation workflow runs the same capture script with synthetic packs and publishes all three screens in the `library-simulator-screenshots` artifact for PR review.
