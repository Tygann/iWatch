# Development workflow

1. Read `AGENTS.md` and the relevant product or architecture notes. For new work, use current GitHub `main`. For work that is continuing, verify the branch or pull request in the handoff and use its current GitHub revision. Check the working tree and use an isolated checkout when needed to preserve existing changes.
2. Make the smallest complete change. Add focused regression coverage when existing tests miss a failure mode. Review the scoped diff and run `git diff --check` and the applicable scripts under `scripts/`.
3. Verify app and test changes on an iPhone simulator. Use XcodeBuildMCP on a Mac for interactive builds and visual checks. From Codex Cloud on Linux, use GitHub Actions for simulator verification and the GitHub connector to publish changes and inspect checks when shell Git is unavailable.
4. Commit and push when the required checks pass. Push directly to `main` for small changes covered by completed checks where repository rules allow it. Use a draft PR to get required macOS results before landing. Watch CI through completion, investigate failures, and report any checks still unverified.

## Refresh a cloud checkout

Run `scripts/refresh-cloud-checkout.sh` for new cloud tasks based on `main` and again after the change lands on GitHub `main`. Use the path it prints for subsequent commands. The helper fetches `origin/main` and fast-forwards a clean checkout when safe. If the existing checkout has edits or diverged commits, it creates a temporary detached worktree at the fetched commit and leaves the existing checkout intact. To resume a task branch or pull request, fetch and verify that ref in a separate clean checkout if needed. Use `git worktree remove PATH` to clean up a temporary worktree once its work is published and it is clean.

For work based on `main`, if the seed checkout predates the helper, fetch `origin/main` and create a clean worktree there first. If shell Git cannot fetch with network access enabled, verify the intended ref through the GitHub connector and report any checkout blocker. A stale checkout can still be useful for recovering earlier local edits.

## GitHub Actions verification

The **iOS verification** workflow runs repository checks on Linux for pushes to `main` and pull requests. Documentation-only changes can finish without acquiring a macOS runner.

The Linux job tests the selector against sample Git diffs and checks the workflow outputs. The selector combines the coverage requested by every changed path.

| Change | Simulator coverage |
| --- | --- |
| Allowlisted cosmetic Settings row icon edits | Notifications Settings navigation at standard and accessibility text sizes |
| Changes confined to dedicated Trakt/library sync files | Sync, Trakt auth, data recovery, and Settings presentation unit suites; Trakt/Sync settings, Watchlist, and library startup recovery UI checks |
| Behavior in Settings, notifications, Library, Browse, or Media Detail | Full `iWatchTests` and the mapped UI flows, including avatar editing for Settings |
| Unit test files only | Full `iWatchTests` |
| Selector, routing tests, or iOS verification workflow only | Settings smoke pair; changes to both routing and its workflow runner also exercise focused sync units and UI |
| Shared app or data code, project configuration, UI test changes, and unmapped paths | Full unit and UI suites |
| `AGENTS.md` and Markdown under `Docs/` only | Linux checks |

CI checks the actual before-and-after source for cosmetic changes. The allowlist covers literal font, foreground, frame, and corner radius values inside `SettingsRowIcon` in `SettingsComponents.swift`. In `SettingsView.swift`, it covers only SF Symbol name substitutions in literal `SettingsNavigationLabel` calls, such as the Share iWatch and About icons in PR #17. Changes to behavior, navigation, accessibility, layout, or other source in `SettingsView.swift` run the Settings behavior route. Unrecognized edits in `SettingsComponents.swift` also take that route. Extend the allowlist with focused routing tests when adding a cosmetic route for another screen. Mixed changes keep the union of focused tests and run the full unit suite if any path calls for it. A broad change takes precedence.

The focused sync route covers dedicated Trakt remote code, the sync repository and link store, and explicitly listed Library Sync and Trakt Settings files. It selects named unit suites and relevant simulator flows. It does not skip the passing macOS pre-merge check for high-impact changes. If a sync diff also touches shared app/session startup, a persistence schema, or an unrelated test, use the broad route. Deletions and renames cannot use the focused shortcut.

The `xcode-27` runner uses Xcode 27.1 and an iPhone 17 simulator running iOS 27.2. It builds the app and test bundles once. Selected test steps reuse that build, and the workflow uploads available result bundles on failure. The native job has an 80-minute cap, with a separate 8-minute simulator boot cap. A measured full verification reached 65m35s and was canceled at the former 65-minute limit even though XCTest finished. The extra headroom lets the result guard and cleanup complete; it does not shorten or skip any selected tests, and timeouts or cancellations still fail required verification.

An update limited to the optional iPhone/Duo layout workflow or its named
Quick Watch fixture runs the standard and accessibility Quick Watch smoke
checks. Changes outside that narrow fixture retain normal coverage. Use the
dedicated manual workflow to independently verify Duo layout.

A shadow-only check compares successful, same-repository PR simulator evidence against
eligible squash merges to protected `main`. It binds the actual tested Git tree
and exact selected tests, uses GitHub's own workflow/job step metadata, and
records a decision without changing any verification. Unknown evidence, reruns,
changes to the verifier, and scope differences all retain the post-merge run.
A matching result is a candidate, not authorization to reuse it, and does not
prove that two independently provisioned runners use an identical toolchain.

The full unit and UI suites run weekly. To run both on demand, open **Actions → iOS verification → Run workflow** and select the branch or ref you want to verify.

### Apple-native verification

For a verification-only Xcode Cloud workflow, choose the shared
`iWatch Cloud Verification` scheme and assign these required Test actions:

| Test plan | Destinations | Scope |
| --- | --- | --- |
| `iWatchFullVerification` | iPhone 17 | Every unit and UI test, including newly added tests |
| `iWatchLayoutVerification` | iPhone 17 and iPhone Duo | The exact four cases in the GitHub iPhone layout workflow |

Both plans disable test-target parallelization and use the Debug fixture build;
the full plan is the default for this additional scheme. The existing
`iWatch` scheme and GitHub test selections remain unchanged. Do not point the
full plan at Duo until broad tests are independently verified for that device;
the layout plan deliberately runs both standard and accessibility-text Quick
Watch and Search account visibility cases on both devices. The plans do not
exclude any full-suite tests or configure retries. Confirm the actual Apple
results report the requested source revision, destination, plan, and complete
selected coverage. Use Test actions only, without Archive, signing for
distribution, or a TestFlight post-action, and do not count a failed or
incomplete action as verification. Apple's
[workflow action documentation](https://developer.apple.com/documentation/xcode/configuring-your-xcode-cloud-workflow-s-actions)
describes selecting a specific test plan.


The Actions run summary shows the selected tier, its reason, the test list, and elapsed times for Linux preflight, build, simulator startup, and test stages. Test timings include app launch and XCTest overhead. Share the run link when waiting for CI.

## Release handoff

For a user-visible change, add a paste-ready bullet under `TestFlight notes` in the PR description. For a direct push, use that heading in the commit body. Repeat the bullet in the chat summary. When squash-merging, include the PR’s `TestFlight notes` section in the squash commit body and verify it on `main`. Internal-only changes such as CI tuning and test maintenance can omit the section.

```text
TestFlight notes
- Settings now uses colored icons to make options easier to spot.
```

When preparing notes for an uploaded build, review the changes since the last recorded build, consolidate related bullets, and add two to four focused requests under `Please test`. Record the final notes in `Docs/releases/ReleaseHistory.md` with the build number and source commit.

Run **iOS verification** manually on the exact revision before a public App Store release and confirm both full suites pass. Internal TestFlight builds can use the applicable pre-merge coverage above. Use `Docs/CLOUDKIT_RELEASE_CHECKLIST.md` for live CloudKit checks. Xcode Cloud handles archives, signing, and TestFlight or App Store distribution under its App Store Connect workflow settings. Keep distribution cadence and production credentials there. Simulator jobs use test configuration and require no production credentials.

Use `Docs/DEVELOPMENT_LOG.md` for durable implementation notes and `Docs/NEXT_STEPS.md` for explicitly deferred work.
