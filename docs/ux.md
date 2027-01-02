# CirrusRetro visual conventions

M6A applies these conventions to the iPhone Library. The System, Game and Now Playing treatments below describe later phases.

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
| System | Fade the console photograph vertically into black, then show the system name, game search and a text-only game list. |
| Game | Use a fixed-height cover header with a centered crop, Music/Everything selection, a prominent **Play music** button and track rows with `Composer · Duration` metadata. |
| Now Playing | Show cover art, track metadata, progress, transport, repeat and shuffle. |

## Simulator captures

With full Xcode and an installed iOS runtime, run the following from the repository root. Use a new output directory outside the checkout. The optional second argument stages existing `.cirruspack` files on a fresh local simulator. Without it, the app-hosted test uses the repository's synthetic packs.

```sh
scripts/capture-library /tmp/cirrus-library-m6a \
  "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Cirrus Packs"
```

The script tries compact iPhone models first, starting with iPhone SE (3rd generation), and uses an available iPhone on the selected runtime if those models are incompatible. Set `LIBRARY_SIM_DEVICE` and `LIBRARY_SIM_OS` to select a specific device type and runtime. The test renders the Library in a viewport at most 375 × 667 points, including on larger simulator models. The script exports default and Accessibility Extra Extra Extra Large screenshots from the test result to `screenshots/` and removes the temporary simulator. Review all three full console names and photos as you scroll. At accessibility sizes, check that row titles wrap, imagery leaves room for the names and the safe areas remain clear. Keep private pack captures local.

The Library presentation workflow runs the same capture script with synthetic packs and publishes the screenshots for PR review.
