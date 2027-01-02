# Native NSF playback

Cirrus Retro targets iOS/iPadOS 16 and later. Import a raw base-APU NSF through Files, choose a track and press Play. Pause retains the position. Stop restarts the selected track on the next Play. Changing tracks during playback starts the new track. The app keeps one validated file in Application Support and restores it on launch. A failed replacement preserves the previous local copy. Files provider access is security-scoped, coordinated and size-limited while reading. The metadata decoder tries UTF-8 then Latin-1.

## Build and verify remotely

The Native iOS PR job uses a standard macOS ARM64 runner in this public repository. Device compilation is unsigned. Simulator XCTest uses the app as its host and generated music from the [Milestone 1 fixture](../tests/fixture.py). Apple enrollment and signing secrets are unnecessary for this job. The separate Portable NSF workflow retains Release and sanitizer coverage. [Runner billing and hardware](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)

On the hosted Mac, `scripts/build-ios-core` builds the exact GME revision and patched translation unit from the portable CMake build twice. It combines the C adapter and GME archives into a static library under each SDK name. The checked-in Xcode project selects by platform. Keep the device and simulator ARM64 archives separate. The script also generates the test bundle's two fixture inputs. The build, simulator selection and test commands are in the [native workflow](../.github/workflows/ios.yml).

## Audio ownership and cancellation

One serial dispatch queue owns the opaque handle from open through close, the AVAudioEngine graph and the producer timer. A Files provider can block independently of this queue. Each timer event renders at most one 512-frame block of 44.1 kHz, interleaved signed 16-bit stereo. Pending timer ticks coalesce. Stop and track changes queue behind a single active render. The C API disables GME's initial silence search. Its CPU runner already uses bounded emulated clock slices. A hash-guarded patch now rejects more than 8,192 CPU dispatches within one internal emulation quantum (about 50 ms of emulated audio). This catches pathological guest scheduling even for small PCM requests. A rejected block never enters the ring. Some syntactically valid files with extreme timing may therefore fail playback.

The single-producer/single-consumer ring holds 2,048 stereo frames (46.4 ms). Acquire/release indices publish samples and reclaim slots. The source node reads only available frames, converts to planar float, and zero-fills any shortfall. Its render block retains its storage when the graph is built. Playback never resets a live ring. Stop or reselection discards the entire graph, while pause keeps the queue and unread PCM. The mixer converts the source format for the current output route. Backgrounding pauses playback. Full interruption, route and background controls belong to Milestone 3.

Linux Release passed all five CTest entries, including the four Milestone 1 regressions. The new test exercises counter wrap, full/partial reads, stereo conversion and silence. With a synthetic 1 µs guest play period, the first 512-frame request returned a controlled error in 0.289 ms in one Linux x86-64 run. This measures a work-limit case, not an iOS scheduling deadline. Hosted XCTest also times guest rejection on ARM64 and waits for the live producer to refill beyond the ring capacity. It checks actual AVAudioEngine start/pause/resume/stop, track changes, malformed replacement, size bounds, a guest warning, and two pitches and underrun silence through the source node in offline rendering mode. See the PR check results for execution status. Device latency, battery, output routing and listening quality require owner hardware.

## Personal installation and renewal

For an owner with no development Mac, the most practical path is a private **owner-only internal TestFlight group**. The owner registered the bundle ID and created the matching App Store Connect record. Archive a reviewed revision on hosted macOS, sign for App Store Connect, upload a uniquely numbered build, add it to the internal group after processing, and install through TestFlight on the owner’s iPhone. Keep the bundle ID stable across updates. The protected GitHub Actions job below uses the existing hosted development path. Apple's initial Xcode Cloud onboarding requires Xcode. Keep signing material private, scoped to that trusted job, and outside pull-request workflows. Each TestFlight build expires after 90 days. Upload and install a replacement in advance (for example every 60 days), renew the membership annually, and monitor certificate/profile expirations. The first signed upload requires owner-provided credentials. [Internal testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/) · [Program enrollment and fee](https://developer.apple.com/help/account/membership/program-enrollment/)

| Route | Installation and recurring work |
| --- | --- |
| Free Personal Team | Xcode signs for personal devices. Provisioning expires after seven days, requiring frequent reprovisioning and reinstall. This depends on access to Xcode and the device and is a poor fit for sustained remote use. [Apple account comparison](https://developer.apple.com/help/account/basics/about-your-developer-account/) |
| Paid ad hoc | Register the iPhone and iPad UDIDs, create an App ID, distribution certificate and ad hoc profile, then archive and export a signed IPA on a trusted hosted Mac. Apple documents Device Hub or Apple Configurator for installation, which needs a suitable device-installation host. Check the embedded profile's actual ExpirationDate and certificate validity. Renew, re-sign and reinstall before expiry or after a device change. [Ad hoc profile](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile/) · [Registered-device installation](https://developer.apple.com/documentation/xcode/distributing-your-app-to-registered-devices/) · [Profile expiry](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) |

The owner authorized internal TestFlight delivery for personal devices. The statically linked engine retains the LGPL/MIT obligations in the [license audit](milestone-1.md). Sharing even one build with a friend requires the outstanding relinking and licensing review.

**Owner device acceptance:** install the reviewed signed revision on the owner’s iPhone. Import the generated pulse.nsf from Files, verify the default second track, compare both pitches, pause/resume, stop/restart and switch tracks while playing. Try a malformed file and reopen the app offline. Record device model, OS, build, output route and any dropouts or unexpected behavior in the PR. Keep secrets and device identifiers out of the report.

## Deliver the authorized owner-only TestFlight build

The registered bundle ID is `org.cirrusretro.player`. Prepare an internal group named **Owner** in App Store Connect → Apps → Cirrus Retro → TestFlight → Internal Testing. Add only the owner's Apple Account. Before approving each upload, inspect every internal group, including the default group. Every group that automatically receives this build must have only the owner as a tester or have automatic delivery disabled. If you cannot establish this for all receiving groups, stop before upload. Assign the processed build manually only to **Owner**. [Apple internal tester groups](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)

**Activate automatic delivery in this order.** Keep the owner as required reviewer throughout setup. Keep administrator bypass disabled.

1. Under Settings → Rules → Rulesets, restrict creation, update and deletion of tags matching `owner-testflight-*` to the owner. If using the repository-admin bypass, the owner must be the sole person with that role. Keep write access to `main` trusted.
2. Land the reviewed automation on `main` with explicit owner approval. New feature revisions must include the **Owner TestFlight request** workflow. That workflow has no permissions or secrets. It signals **Owner TestFlight**, which runs the policy from the default branch.
3. Under Settings → Environments → **owner-testflight** → Deployment branches and tags, select **Selected branches and tags**. Add a **branch** rule for exactly `main` and remove **all tag rules**, including `owner-testflight-*`. Confirm that only this branch can deploy. This prevents a historical tag workflow or a feature workflow from requesting the signing secrets. Resolve any pending legacy deployments before cutover.
4. Add `OWNER_TESTFLIGHT_EMAIL` as an environment **variable**, using the Apple Account email shown for the owner in TestFlight. Keep the existing signing secrets in this environment.
5. Demonstrate that the eligibility check rejects an unreviewed PR head and accepts a reviewed head. With the main-only environment policy in place, the owner can clear **Required reviewers** to enable unattended delivery. Restore the required reviewer to pause unattended delivery.

**Apple upload key.** In App Store Connect → Users and Access → Integrations → App Store Connect API, generate the **Cirrus Retro TestFlight** Team Key with the **Developer** role. Apple grants that role across the team’s apps, including for a key named for a single project. Download its `.p8` file and record the Key ID and Issuer ID. Keep a private recovery copy. Xcode uses this key for upload authentication. The owner supplies the signing identity and profile separately. [Apple API keys](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api)

**Manual signing identity.** Reuse a valid **Apple Distribution** identity if the owner has its private key. To create one, use a trusted computer. On macOS, use Keychain Access → Certificate Assistant → Request a Certificate From a Certificate Authority, enter your email and a descriptive common name, and select **Saved to disk**. Upload the resulting CSR in Apple Developer → Certificates → **+** → **Apple Distribution**. Download and open the issued certificate on that same computer. Under Keychain Access → My Certificates, expand the certificate to verify its private key, select the identity and export a password-protected `.p12`. Store that password privately. If the team has reached its certificate limit, identify an existing usable identity before considering revocation. [Apple CSR instructions](https://developer.apple.com/help/account/certificates/create-a-certificate-signing-request/) · [Certificate management](https://developer.apple.com/help/account/certificates/certificates-overview/)

A Mac and Xcode are optional for this credential step. With OpenSSL on a trusted computer, create a new private directory outside the repository, then run the commands below there. The first two commands create an encrypted RSA key and CSR and prompt for the passphrase and subject. Upload only `distribution.csr` to the Apple Distribution form. After downloading the issued certificate as `distribution.cer`, the last two commands package it with the original key for the runner.

```sh
umask 077
openssl genrsa -aes256 -out distribution.key 2048
openssl req -new -sha256 -key distribution.key -out distribution.csr
openssl x509 -inform DER -in distribution.cer -out distribution.pem
openssl pkcs12 -export -inkey distribution.key -in distribution.pem -out distribution.p12 \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
```

**Provisioning profile.** In Apple Developer → Profiles → **+**, choose **App Store Connect** under Distribution. Select the explicit App ID for `org.cirrusretro.player`, choose the exact Apple Distribution certificate above, name the profile **Cirrus Retro App Store**, generate and download the `.mobileprovision` file. Record the profile and certificate expiry dates. [Apple profile instructions](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/)

In that protected **GitHub environment**, add the following values directly from the owner's browser. Do this outside the repository-wide Actions secrets page.

| Type | Name | Value |
| --- | --- | --- |
| Environment secret | `ASC_PRIVATE_KEY` | Entire downloaded .p8 text with its BEGIN and END lines |
| Environment secret | `DISTRIBUTION_P12_BASE64` | Base64 of the exported binary .p12 |
| Environment secret | `DISTRIBUTION_P12_PASSWORD` | Its export password |
| Environment secret | `APP_STORE_PROFILE_BASE64` | Base64 of the downloaded binary .mobileprovision |
| Environment variable | `ASC_KEY_ID` | Team Key ID from Integrations |
| Environment variable | `ASC_ISSUER_ID` | Issuer ID from Integrations |
| Environment variable | `APPLE_TEAM_ID` | Team ID from Apple Developer → Membership details |

On macOS, copy a binary file as one Base64 line using `openssl base64 -A -in distribution.p12 | pbcopy`. Paste directly into the corresponding environment secret. Repeat with the downloaded profile filename for `APP_STORE_PROFILE_BASE64`. The .p8 secret uses its original text. The same OpenSSL command can feed a trusted clipboard utility on another platform. [GitHub signing secrets](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)

**Upload.** After review and CI, push one new lightweight delivery tag at the open milestone PR head. Use a new tag for each intentional delivery. The protected tag requests signing. The default-branch workflow checks its target, the required native Codex review receipt(s) under the [adaptive review policy](milestone-workflow.md#adaptive-review-evidence), a clean final verdict at the tagged head, and the latest matching PR jobs for Linux Release, Sanitizers and native iOS. It fails closed on missing or unrecognized evidence. To check eligibility without a delivery run, use a trusted checkout with read-only GitHub access and run `scripts/verify-testflight FULL_SHA` (add `--tag TAG` to check the published tag too).

A credential-free runner builds the archive at that SHA. A fresh runner uses the trusted signing script, rechecks eligibility, and checks the **Owner** group and every automatically receiving internal group through the Apple API before internal-only export. When a reviewer is still enabled, approve only after checking the candidate SHA shown in the verify job. The workflow run itself is attached to the trusted main revision. Build numbering continues from the existing Owner TestFlight workflow. Inspect App Store Connect before initiating a new delivery after an upload failure.

**Install.** Wait for processing. Resolve any export-compliance question in the app's TestFlight tab (the app reads local files and synthesizes audio). Verify the build is marked **Internal**, assign it to **Owner**, and install through TestFlight on the owner’s iPhone using the invited account. For a renewal, tag a reviewed commit with a new tag and install the new build before the prior one expires. Before certificate or profile expiry, export a valid matching identity and regenerate the profile, then update the protected signing secrets together. For a revoked API key, replace the protected key and key ID. Record device listening results on the PR.
