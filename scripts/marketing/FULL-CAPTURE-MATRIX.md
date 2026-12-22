# Full native iWatch capture matrix
The single-scene Apple cloud proof remains independent. A future full run must
produce the following native PNG sets before the shared renderer runs:

| Profile | Native image | Layout | Themes |
| --- | --- | --- | --- |
| iphone | 1206 × 2622 | portrait | dark and light |
| duo-outer | 1398 × 2034 | folded portrait | dark |
| duo-inner | 2853 × 2007 | fully open landscape | dark |
| ipad | 2752 × 2064 | landscape | dark |

All profiles use the same five scene keys in this order: Shows, Episode Progress,
Movies Watchlist, Search, and Movie Details. Capture Episode Progress with the
approved Severance demo; use the approved regular demo for the other four.
Keep the catalog snapshots and artwork off GitHub, stage them only in an
authorized disposable capture environment, and never fall back to live account
or network data when captures are run.

Run `validate_set` from `capture_matrix.py` against each **raw** extracted set,
using observed orientation and posture from the native run. The gate rejects
missing or extra scenes and wrong image geometry; do not derive posture from
the file size or treat this gate as proof of Apple run provenance. Verify the
exact build and destination, visual scene contents and private evidence before
calling the set complete. No public artifacts, release, or site publishing.

The Mac reference used the native simulator framebuffer for iPad landscape and
open Duo landscape. An Apple cloud runner must prove the same capabilities on its
actual SDK and destinations. Do not substitute a landscape rotation of a PNG
or resize an XCTest capture to achieve the expected dimensions.

## Full iPad native smoke (isolated Mac)
Use only a disposable exact iPad Pro 13-inch (M5) iOS 27.3 simulator. Stage the
approved offline fixture in the ignored `iWatch/MarketingCaptureMatrixArt/`
directory in an isolated Debug checkout before building. Do not stage the
fixture in a product or publishable build. The full-matrix route terminates
network requests locally and missing seed data fails closed. The existing
single-shot cloud evidence mode uses a separate opt-in and request file.

Build `iWatch-FullIPadCapture` for testing against the explicit simulator UUID.
Boot the same UUID, then start
`python3 ci_scripts/iwatch_landscape_probe.py UUID --five-scenes` on the test host
and run `xcodebuild test-without-building` for that scheme and UUID. Use a private
result path. The watcher stops after five native successful requests and never
targets any simulator other than the one specified. Export the five named PNG
attachments and verify against the full iPad matrix contract. A dedicated
Xcode Cloud workflow must separately verify approved private fixture staging
and exact scheme selection before dispatch; it must not use an archive action.

Generate the lock from the already authorized, frozen offline directory with
`python3 scripts/marketing/private_matrix_inputs.py PRIVATE_SOURCE > PRIVATE_LOCK`.
Keep the lock and source private. In the disposable checkout use
`python3 scripts/marketing/private_matrix_inputs.py PRIVATE_SOURCE --manifest PRIVATE_LOCK --stage-to iWatch/MarketingCaptureMatrixArt`.
This stages a previously reviewed exact fixture, not a live lookup or a way
to grant a runner access. Never force-add the ignored target directory.

For the iPad workflow, use
`python3 scripts/marketing/full_ipad_result.py PRIVATE.xcresult NEW_PRIVATE_OUTPUT --base-sha VERIFIED_SHA --origin PRIVATE_ORIGIN.json`.
The importer checks the exact successful case, destination/runtime, attachment
ownership, all five scenes, geometry and the schema-v1 hash ledger. It accepts
a caller-verified `mac-native` or `xcode-cloud-native` origin, but does not verify
Apple account/build metadata on its own.

## Phone and Duo
The private phone scheme is `iWatch-FullPhoneCapture`. It captures the same
scene order twice on iPhone 18 Pro portrait, using the native XCTest screen
image and independently validating dark and light theme output dimensions.
Use `--profile iphone` with the result importer.

Duo uses two independently selected schemes and results:
`iWatch-FullDuoFoldedCapture` (`--profile duo-outer`) and
`iWatch-FullDuoUnfoldedCapture` (`--profile duo-inner`). Use an exact iPhone
Duo, iOS 27.3 and the Xcode 27.3 SDK with Apple XCTest hinge support. The
folded test verifies the compact portrait surface and the closed hinge;
the unfolded test verifies the fully open hinge and uses
`iwatch_landscape_probe.py UUID --duo-unfolded` to read only native display
3. Do not start the iPad watcher on the Duo. Captures from the wrong test,
posture, display geometry, or device will not pass the handoff.

For a reproducible local run after staging, use
`scripts/marketing/run-private-matrix-profile.sh PROFILE EXACT_UUID PRIVATE_LOCK NEW_PRIVATE_RUN_DIR`.
The local entry point accepts only a clean worktree and a dedicated simulator
named with the `ARC iWatch Matrix` prefix, verifies the lock and exact simulator
before launching, and keeps the build, XCResult, logs and exports outside Git.
The caller can shut down their disposable simulator after the run.

Some local Duo XCResults report the generic model name “iPhone.” For a local
origin the importer resolves the exact result UUID against CoreSimulator and
requires the iPhone Duo hardware identifier on iOS 27.3. It does not infer the
hardware from an attachment size or accept generic Apple-hosted labels.

## Apple Xcode Cloud (manual, private, test-only)
Use the separate `arc/iwatch-native-matrix` branch. The indexed
`iWatch-MarketingCapture` scheme on this branch selects only
`MarketingCaptureUITests/testCaptureFullCloudProfile()`. Do not repoint or
replace the single-scene workflow/build-179 branch.

Create one manual-only Test iOS action per workflow. Use Xcode 27.3, iOS 27.3,
the indexed scheme, an exact destination below, and no archive, deploy,
distribution or post-action. The workflow names are checked exactly.

| Workflow | IWATCH_MATRIX_PROFILE | One destination |
| --- | --- | --- |
| Marketing Matrix iPhone (Private) | iphone | iPhone 18 Pro |
| Marketing Matrix Duo Folded (Private) | duo-outer | iPhone Duo |
| Marketing Matrix Duo Unfolded (Private) | duo-inner | iPhone Duo |
| Marketing Matrix iPad (Private) | ipad | iPad Pro 13-inch (M5) |

Set `IWATCH_FIXTURE_SHA256` to the exact approved **archive** checksum. At
dispatch, set `IWATCH_FIXTURE_URL` as an Xcode Cloud secret: an R2 S3 API
presigned GET for one exact private `/BUCKET/iwatch-matrix/OBJECT.tgz` with
a short expiry (at most one hour, allow for queue time). Use scoped
temporary signing; no general R2 keys or public object URLs in Apple. Do
not store the URL in a repo, log, result, or chat. Remove/rotate the
temporary secret when done. Use no `TEST_RUNNER_` key in workflow settings;
Apple automatically forwards the plain variable names to XCTest. Only
the pre-build host fetches the private archive, refuses redirects, checks
the compressed bytes before unpacking and verifies the exact manifest
before moving resources into the isolated Debug checkout.

Review the exact branch and commit before dispatch. Import the private result
with the explicit profile, verified Apple build number, origin link and
source SHA. The dispatcher records only the Apple-nominated destination,
UUID, runtime, build and commit (no secrets). The importer compares this
evidence to the result and verified origin, including for generic Duo result
labels. Retain results privately; never place native output on GitHub or
publish it from this workflow.

### If manual start cannot list an indexed branch
Prefer manual start and confirm the selected source commit in App Store
Connect. If the workflow editor can see the matrix branch but the manual
start chooser cannot, set a temporary Branch Changes condition on the exact
`arc/iwatch-native-matrix` branch (no wildcard, PR condition, or defaults).
Verify the four private Test-only workflows and their scoped, unexpired
fixture URLs first; then one reviewed docs-only fast-forward on that branch
can start the four independent tests. This works with the existing exact
branch guard. Read back each build's source SHA, profile and destination
before accepting the evidence, then remove the temporary automatic
conditions. Do not repoint the historical single-scene branch or change
release workflows. If a saved branch rule already triggered a build, do
not dispatch a duplicate.

Alternatively use the official App Store Connect API with an already
authorized session: list the repository's Git references, require the
non-deleted canonical `refs/heads/arc/iwatch-native-matrix`, then use its
opaque `scmGitReferences` ID as `sourceBranchOrTag` when creating the build
run for the exact private workflow. Never fall back to an implicit default
branch if lookup fails.

### Permanent private fixture access

The dedicated Apple test workflows can use the private R2 bucket
`marketing-fixtures`, with a non-expiring object-read-only account key.
Set `MARKETING_R2_ACCESS_KEY_ID` and `MARKETING_R2_SECRET_ACCESS_KEY` as
redacted variables **in these test-only workflows**, not as product-wide
or release variables. `IWATCH_FIXTURE_SHA256` selects the exact immutable
`approved/iwatch/<sha256>.tgz` object. The fetch validates the exact digest,
compressed size, and fixture manifest before staging; no URL needs renewal.
The old signed URL input remains available only as an explicit short-lived
fallback. Portfolio owns the writer tools. Keep credentials and fixtures out
of Git, simulator config, and test artifacts.

### Optional private Studio post-test upload

The existing native XCResult export remains the default. The app-owned exporter
and dependencies now live in `ci_scripts` (the former script paths are compatibility
entrypoints). This supports the test-only Xcode Cloud post-build host, which may
not have a complete repository checkout. See Apple's
[custom scripts](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts)
and [environment variables](https://developer.apple.com/documentation/xcode/environment-variable-reference).

Enable `IWATCH_STUDIO_POST_TEST=1` only on the exact manually triggered private
marketing workflow after Portfolio's lease transport and authenticated action
log extraction have been configured and verified. Do not set it for production,
archive, distribution, or other workflows. The post script requires a successful
`test-without-building`, the dedicated branch, scheme, workflow/profile,
destination and runtime. It reads only the build-specific lease in the existing
private bucket using the already configured scoped read-only credentials; a
missing lease (404) leaves the standard Apple artifact workflow unchanged.
The lease must match the actual build, product, workflow, commit, profile,
appearance and optional pinned fixture digest.

The source exporter uses `CI_RESULT_BUNDLE_PATH` and verifies the original
successful XCTest's device attestation, exact capture inventory and geometry.
Only the native PNG files and `capture.json` are compressed into a bounded
archive. The upload uses the exact short-lived create-only URL and signed
headers supplied in the private lease. No permanent writer credential is
provided to the app. The only receipt printed is a canonical
`STUDIO_NATIVE_RECEIPT_V1` digest/identity marker after a successful upload.
Portfolio independently verifies the exact completed Apple TEST action and
authenticated log receipt before importing its archive. No URL, credential, or
capture contents are printed. No new archive/distribution action is added.

This route requires a live test-only proof before routine use: confirm post-test
environment and result bundle availability, exact Apple action log/member
format, actual R2 conditional-create behavior and native output verification.
The old private XCResult workflow remains available if the optional proof fails.

The first standalone native transfer proof is scoped to the existing exact iWatch iPad Matrix workflow (ID `3faac9ff-07fb-42c7-a96e-f71f10c27034`), dark iPad profile, and matching product. Its explicit run-bound private lease is the opt-in: without a lease the hook exits with no export/upload. No new Apple workflow variable is needed; `ipad-proof` remains an optional equivalent exact guard. Keep the general `1` matrix opt-in unset until this transfer is independently verified. The old captured Apple results are not altered.
