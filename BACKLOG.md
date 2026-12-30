# Backlog

Reconcile at each milestone boundary. ROADMAP.md defines active scope; do not implement deferred items without authorization or an established maintenance need.

| Item | Status / target |
| --- | --- |
| ITMS-90725 SDK requirement | Resolved for practical purposes: Xcode 27.1 migration landed in PR #4, archive SDK verified per milestone documentation, and owner reports no repeat warning. No explicit Apple clearance observed. Verify SDK on future deliveries. |
| Hosted Xcode 27 runner | Keep the working xcode-27 runner. Revisit on a verified stable replacement or a reproducible build failure. Earlier simulator audio startup RPC timeout passed on retry/final head. |
| Sustainable TestFlight renewal and signing | Weekly subscription-backed check targets days 54–60. Inspect the protected signing dates on upload and update in place. See [renewal and recovery](docs/milestone-4.md). |
| External TestFlight sharing | Optional; review LGPL/GPL obligations, notices, corresponding source and recipient rights before inviting friends. |
| Battery, memory, audio fidelity and accessibility | Portable hour-render baseline recorded. Physical battery, sustained playback, route fidelity and VoiceOver acceptance are tracked per build in the milestone PR. |
| Additional formats and broader VGM compatibility | Post-MVP. Each added core or playback profile requires its own audible seek fixture, sequential-output comparison, transport, endpoint, responsiveness and resource checks before enabling it. |
| Playlists, channel controls, visualizations | Post-MVP. |
| iPad-specific development | Indefinitely deferred; iPhone only. |
| Fully automated cloud session handoffs | Deferred unless supported subscription-only capability becomes available; use established fallback. |
| M5A package interoperability | Complete; imported v1 packages and validated interoperability. Revisit compatibility only for future contract changes. |
| Builder B6C contract and B6D acceptance | Complete. The owner accepted Player 0.5.6 build 21 and [PR #19](https://github.com/millerx/cirrusretro-ios/pull/19) merged. |
| Personal NES collection | The permanent Builder package uses collection ID `nes`. Update the app in place and preserve music, listening preferences and identities. Retain the [0.5.5 decoder issue inventory](docs/nes-playback-issues-0.5.5.md). |
| Console display names | Player 0.5.8 maintenance. Verify the existing NES installation displays Nintendo Entertainment System after updating. Cover v1 fallback, duplicate console labels, search and revision stability in catalog tests. |
| Favorites | Intentionally retired in Player 0.5.9. |
| Custom queue management | Intentionally retired in Player 0.5.10. Player follows the selected soundtrack section and retains Shuffle, Repeat, and Previous and Next Track controls. |
| M5B hierarchy and scale | Owner reports M5B complete; retain milestone PR evidence for navigation, search and offline acceptance. See [M5B](docs/milestone-5b.md). |
| App Store Connect export-compliance questionnaire | The M5B assessment supports Boolean `ITSAppUsesNonExemptEncryption = false`; the Release archive check enforces the type and value. Resolved: owner confirms 0.5.1 no longer prompts for encryption documentation. Already-uploaded 0.5.0 (11) must be handled manually. Reassess if the app or linked dependencies add encryption. |
| Curated timing metadata | M5C implements approved Player timing defaults using available reliable metadata. Existing v1 rejects unknown fields; coordinate a separately versioned Builder contract before adding curated timing fields. See the [proposed field semantics and compatibility plan](docs/milestone-5c.md#curated-timing-compatibility). |
| Subsequent library milestones | M5C complete. The owner accepted 0.5.2 (14) on iPhone and [PR #12](https://github.com/millerx/cirrusretro-ios/pull/12) merged. M5D complete. Owner accepted 0.5.3 (15) and PR #13 merged. 0.5.4 delivered the media and seeking changes. 0.5.5 covers [NES playback compatibility](docs/nes-compatibility.md). The owner accepted build 20. Remaining [playback issues](docs/nes-playback-issues-0.5.5.md) are listed by file SHA-256 and native subsong. M6 UI polish remains deferred. See ROADMAP.md for versions. |
