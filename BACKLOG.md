# Backlog

Reconcile at each milestone boundary. ROADMAP.md defines active scope; do not implement deferred items without authorization or an established maintenance need.

| Item | Status / target |
| --- | --- |
| ITMS-90725 SDK requirement | Resolved for practical purposes: Xcode 27.1 migration landed in PR #4, archive SDK verified per milestone documentation, and owner reports no repeat warning. No explicit Apple clearance observed. Verify SDK on future deliveries. |
| Hosted Xcode 27 runner | Keep the working xcode-27 runner. Revisit on a verified stable replacement or a reproducible build failure. Earlier simulator audio startup RPC timeout passed on retry/final head. |
| Sustainable TestFlight renewal and signing | Weekly subscription-backed check targets days 54–60. Inspect the protected signing dates on upload and update in place. See [renewal and recovery](docs/milestone-4.md). |
| External TestFlight sharing | Optional; review LGPL/GPL obligations, notices, corresponding source and recipient rights before inviting friends. |
| Battery, memory, audio fidelity and accessibility | Portable hour-render baseline recorded. Physical battery, sustained playback, route fidelity and VoiceOver acceptance are tracked per build in the milestone PR. |
| Additional formats and broader VGM compatibility | Post-MVP; audit and test individually. |
| Playlists, channel controls, visualizations | Post-MVP. |
| iPad-specific development | Indefinitely deferred; iPhone only. |
| Fully automated cloud session handoffs | Deferred unless supported subscription-only capability becomes available; use established fallback. |
| M5A package interoperability | Active. Pin the v1 Builder contract, restrict package VGM to its published PSG profile, and verify offline revisions and removal on iPhone. |
| Cross-project capacity and identity | Before full-console acceptance, agree on independent namespaces or a versioned larger/sharded contract, cross-shard identity and atomic updates. Measure real manifests, file counts, disk space and iPhone performance. |
| Subsequent library milestones | Proposed M5B hierarchy, M5C timing and playback policies, M5D shuffle/repeat/favorites, M5E NES integration and M6 UI polish. See ROADMAP.md for versions. |
