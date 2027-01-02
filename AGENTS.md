# Engineering instructions for agents

## Product and distribution objectives

The primary objective is personal installation and ongoing use on the owner's iPhone. Limited sharing with a friend through TestFlight is optional. Public App Store release and monetization are out of scope. Prefer a sustainable remote signing and installation workflow; account for provisioning and beta expiration. Public source visibility does not waive dependency licenses; review obligations for any binary sharing, including TestFlight.

## Scope and architecture
- Target native iPhone only for current development; iPad-specific work and testing are deferred. Preserve portable architecture. Use SwiftUI for the application, portable C/C++ for emulation, and a narrow C-compatible API with opaque handles, explicit ownership and documented error handling.
- Prefer proven upstream emulator implementations over rewriting sound chips. Audit actual dependencies and licenses before incorporating code; pin upstream revisions and retain notices.
- Keep the core independent of Apple frameworks, browser APIs and Emscripten. Use reproducible CMake or equivalent portable builds and Linux tests.
- Plan AVAudioEngine integration with bounded buffering; avoid allocations, blocking, locks and file I/O on the real-time audio callback. Define sample format, rate, channels, lifecycle and thread ownership.
- Offline-first; import through Files and store locally. No backend or analytics by default. Plan background audio, interruptions, route changes and Now Playing controls.
- Treat imported files as untrusted; validate bounds and sizes, handle malformed inputs and use sanitizers where available.

## Dependency licensing policy

- Prefer permissive or LGPL dependencies when technically comparable, but GPL dependencies are permitted for private owner-only use when they offer meaningful advantages in fidelity, compatibility, maintainability or development effort. Do not engineer around GPL merely to avoid it.
- Audit exact versions, enabled components, license compatibility and notices; retain corresponding source and patches. Do not assume public source visibility grants reuse rights.
- External binary sharing, including TestFlight invitations to friends, remains a separate gate: assess combined-work licensing, corresponding source, recipient rights and Apple delivery restrictions before sharing. Escalate material tradeoffs affecting optional sharing or the project's own license; do not choose a project license without owner approval. Private use alone is not a reason to reject GPL.

## Workflow
- Read ROADMAP.md before implementation. Keep tasks focused on the current milestone. Use feature branches and pull requests. After the owner explicitly confirms physical iPhone acceptance for the delivered build, the implementation agent may merge its in-scope PR without separate approval, provided the accepted source SHA still matches the PR head, required independent reviews and final-head CI pass, material findings are resolved, and no owner decision remains outstanding. Never bypass protections or enable unattended auto-merge; if the head changes, revalidate and obtain acceptance for the replacement build.
- Use the milestone app version in ROADMAP.md for both Debug and Release. The Owner TestFlight workflow supplies an independently increasing build number for each delivery.
- The owner gives standing approval to commit and push feature-branch changes, run existing CI, and upload reviewed and tested owner-only TestFlight builds within the established budget and security constraints. Use the protected delivery workflow. Agents are authorized to perform Review deployments → owner-testflight → Approve and deploy for an eligible owner-only build after verifying the reviewed SHA, required CI, trusted workflow and existing audience/security checks. Never bypass or weaken protection; escalate if approval is unavailable or checks fail. Escalate only significant exceptions or actions that require the owner.
- **Standing authorization for supplemental owner-only verification builds:** During an authorized milestone or in-scope bug investigation, agents may request additional *non-final* TestFlight builds to answer a concrete physical-device question without asking the owner for permission for each build. Each candidate must use the existing protected owner-only delivery path, the exact open PR head, the required independent review receipt(s) under the adaptive policy, final-head Linux/iPhone CI, trusted tag provenance, signing and audience checks. This permission does not authorize bypassing a failed check, minting an owner-authenticated tag without valid credentials, adding testers, changing protections, or treating diagnostic upload as physical acceptance. If the existing owner-authenticated tag route is inaccessible, explain the operational blocker and request only the necessary tag action rather than treating each build as a new product authorization. See docs/milestone-workflow.md for labeling, evidence, and bounded retries.
- When a major milestone build is available in personal TestFlight, notify the owner with its app version, build number and a short iPhone acceptance checklist. Keep the PR open through physical verification. After verification, record the owner's acceptance, verify the merge gates, merge and report the PR link and resulting commit.
- Document build commands, dependency provenance, decisions, test results and limitations. Never claim an iOS build or device test passed unless actually executed.
- Develop portable code in Codex Cloud; use hosted macOS CI for Xcode compilation and simulator tests. Prefer Xcode Cloud for TestFlight, with GitHub Actions macOS as an alternative. Do not assume signing or Apple enrollment is configured.
- Do not commit secrets, signing assets, copyrighted game music or ROMs without redistribution rights. Use original synthetic or explicitly redistributable fixtures with provenance.
- Preserve upstream copyright notices. Do not select a project license or publish a release before the owner approves licensing. Flag copyleft and App Store compatibility questions.
- Keep independent-project attribution to Multimedia Mike; do not imply endorsement.

## Model selection and reasoning effort

Use the lightest available model and effort that reliably meets the task's quality bar. Model names and availability may change; the following are guidance as of November 2026, not hard dependencies.

| Work | Preferred model | Effort |
| --- | --- | --- |
| Milestone 1 feasibility, dependency and license audit, C ABI design | GPT-6.2 Astra | High |
| Routine implementation, SwiftUI, tests and CI | GPT-6.2 Sol | Medium |
| Native audio integration, concurrency, emulator portability and difficult debugging | GPT-6.2 Astra | High |
| Small mechanical edits and documentation | GPT-6 Luna or economical available equivalent | Low or Medium |
| Independent milestone review, security and audio correctness | GPT-6.2 Astra | High; Extra High only for unresolved difficult issues |

If Astra is unavailable, use Sol at High for demanding work. Use the closest available equivalent if named models are unavailable. Escalate after repeated failed attempts or when evidence reveals a high-risk design issue; do not spend repeated expensive runs on an unchanged hypothesis. De-escalate for bounded follow-up work. Prefer a fresh review session for major changes. Record model/effort if known, tests and remaining risks in milestone PRs. These instructions guide the operator's model selection; agents must not assume they can change their own model or authorize extra spending. Ask the owner to select a stronger model if needed. Revisit guidance as models change: https://developers.openai.com/api/docs/guides/model-selection

## Autonomous milestone workflow

See the [milestone runbook](docs/milestone-workflow.md) for supported handoffs and fallbacks.

- Owner authorizes major milestones and retains final merge authority. Agents make routine engineering decisions independently; escalate significant blockers, security or licensing risks, material scope/architecture changes, unexpected costs and major opportunities.
- GitHub PRs are the authoritative communication channel. Implementation owns changes; independent reviewer owns findings. Default sequence: implementation and tests, independent review pass 1, any required corrections and follow-up review, then final-head CI. Anchor reviews to commit SHAs, classify findings, record dispositions and defer unrelated improvements. Agent-performed merge is authorized only after the owner confirms physical acceptance and all merge gates are met.
- **Adaptive independent review:** one comprehensive, complete, clean first review on the unchanged final PR head suffices for routine presentation/documentation work if the trusted TestFlight verifier accepts the scope and review evidence. Require two passes for material findings, inconclusive reviews, changed heads, uncertain scope, and high-risk changes (audio/emulator correctness, import/package validation, persistence/destructive migration, network/artwork consent and security, dependency/licensing, signing, CI, or review/release policy). Record the scope and rationale; don't split sensitive logic into presentation files to evade review. For eligible routine scope, after the clean first receipt and checking broader review evidence, post `Review scope: routine FULL_SHA` using the authenticated owner identity only; this is a scope attestation, not physical acceptance. Never impersonate the owner; if evidence is unavailable or the trusted verifier cannot certify one pass, use two. See the runbook for the exact scope allowlist and proof requirements. Further independent review is required when the final head is not covered or serious findings remain.
- Keep reports concise and evidence-based. Prefer deterministic CI over redundant agent verification. Reuse implementation context for related fixes and independent review context for the second pass.
- Hard AI budget: owner's existing $100/month ChatGPT subscription. No paid API usage, extra credits, upgrades or new paid services without explicit approval. On quota exhaustion, preserve progress and wait for reset; do not bypass limits. Prefer economical models and bounded attempts.
- Automate handoffs only through supported, verified capabilities; never assume a cloud session can be resumed programmatically. Keep credentials out of public repositories and untrusted PR workflows.

## Physical iPhone ownership boundary
- Only the owner may operate the physical iPhone. Do not launch or use iPhone Mirroring, remote-control the device, automate its UI, or interact with it on the owner's behalf, even if local permissions allow it.
- Local Mac automation, simulator testing, protected TestFlight delivery and preparation of private packages for transfer remain authorized within existing policies. Provide concise instructions for any necessary physical device actions and await owner-reported acceptance.
