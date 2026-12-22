#!/usr/bin/env python3
"""Regression tests for iOS verification routing and workflow outputs."""

from pathlib import Path
import os
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest


ROOT = Path(__file__).resolve().parent.parent
SELECTOR = ROOT / "scripts/select-ios-tests.py"
COMPONENTS = "iWatch/DesignSystem/SettingsComponents.swift"
SETTINGS = "iWatch/Features/Settings/SettingsView.swift"
ROUTING = "scripts/select-ios-tests.py"
UI = "iWatchUITests"
SYNC_SOURCE = "iWatch/Data/Repositories/SyncRepository.swift"
SYNC_UNIT = {
    "iWatchTests/ContentRecoveryTests", "iWatchTests/FoundationRewriteTests",
    "iWatchTests/LibraryPreviewTests", "iWatchTests/MetadataRetentionTests",
    "iWatchTests/SettingsPresentationTests", "iWatchTests/StartupRecoveryTests",
    "iWatchTests/TraktAuthHardeningTests",
}
SYNC_UI = {
    f"{UI}/{UI}/test" + suffix for suffix in (
        "SyncDiagnosticsAtStandardTextSize", "SyncDiagnosticsAtAccessibilityTextSize",
        "TraktSetupCanStillDisconnect", "TraktSetupAtAccessibilityTextSize",
        "TraktConnectedAtAccessibilityTextSize", "SyncNormalOfflineAndSetupStates",
        "TraktConnectAtAccessibilityTextSize", "LibraryStartupRecoveryStandard",
        "LibraryStartupRecoveryAccessibility", "WatchlistMovieMenuMarksWatched",
        "WatchlistMovieMenuAtAccessibilityTextSize",
    )
}
SMOKE = {
    f"{UI}/{UI}/testNotificationSettingsAtStandardTextSize",
    f"{UI}/{UI}/testNotificationSettingsAtAccessibilityTextSize",
}
# Settings app section before the SF Symbol changes in PR #17.
SETTINGS_BEFORE = '''\
    private var appSection: some View {
        Section(SettingsHomeSection.app.rawValue) {
            ShareLink(item: AppDistributionPresentation.shareText) {
                SettingsNavigationLabel(title: "Share iWatch", systemImage: "square.and.arrow.up", tint: .blue)
                    .foregroundStyle(Color.primary)
            }
            .buttonStyle(.plain)
            NavigationLink { AboutView() } label: {
                SettingsNavigationLabel(title: "About", systemImage: "info.circle", tint: .gray)
            }
            .accessibilityIdentifier("settings-about")
        }
    }
'''
SETTINGS_AFTER = SETTINGS_BEFORE.replace('"square.and.arrow.up"', '"square.and.arrow.up.fill"').replace(
    '"info.circle"', '"info.circle.fill"'
)


class RoutingTests(unittest.TestCase):
    def setUp(self):
        self.repo = Path(self.enterContext(TemporaryDirectory()))
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(self.repo)
        self.git("init", "--quiet")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.invalid")
        self.icon = (ROOT / COMPONENTS).read_text()
        self.update(COMPONENTS, self.icon)
        self.update(SETTINGS, SETTINGS_BEFORE)
        for source in (ROOT / UI).glob("*.swift"):
            self.update(f"{UI}/{source.name}", source.read_text())
        for identifier in SYNC_UNIT:
            suite = identifier.split("/")[-1]
            self.update(f"{identifier}.swift", f"struct {suite} {{}}\n")
        self.commit()
        self.base = self.git("rev-parse", "HEAD").strip()

    def git(self, *args):
        return subprocess.check_output(["git", *args], text=True)

    def update(self, filename, content="changed\n"):
        path = Path(filename)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "--quiet", "--allow-empty", "-m", "Test fixture")

    def route(self, *options):
        self.commit()
        subprocess.run(
            [sys.executable, str(SELECTOR), self.base, "HEAD", "--outputs", "outputs", *options],
            check=True, capture_output=True, text=True,
        )
        outputs = dict(line.split("=", 1) for line in Path("outputs").read_text().splitlines())
        Path("outputs").unlink()
        self.unit_selection = set(outputs["unit-selection"].split())
        self.assertEqual(bool(self.unit_selection), outputs["unit-tests"] == "true")
        ui = set(outputs["ui-selection"].split())
        for identifier in ui - {UI}:
            _, suite, method = identifier.split("/")
            self.assertIn(f"func {method}(", Path(f"{UI}/{suite}.swift").read_text())
        return outputs["simulator"], outputs["unit-tests"], ui

    def test_optional_layout_workflow_runs_relevant_smoke_pair(self):
        self.update(".github/workflows/iphone-layout.yml")
        _, _, ui = self.route()
        self.assertEqual(self.unit_selection, set())
        self.assertEqual(ui, {
            f"{UI}/{UI}/testQuickWatchStandard", f"{UI}/{UI}/testQuickWatchAccessibility",
        })

    def test_layout_and_only_quick_watch_fixture_run_relevant_pair(self):
        self.update(".github/workflows/iphone-layout.yml")
        source = Path(f"{UI}/{UI}.swift")
        fixture = source.read_text()
        self.assertIn("Detail navigation stays on", fixture)
        self.update(str(source), fixture.replace("Detail navigation stays on", "Fixture detail navigation stays on"))
        _, _, ui = self.route()
        self.assertEqual(self.unit_selection, set())
        self.assertEqual(ui, {
            f"{UI}/{UI}/testQuickWatchStandard", f"{UI}/{UI}/testQuickWatchAccessibility",
        })

    def test_layout_with_an_unrelated_ui_fixture_change_remains_full(self):
        self.update(".github/workflows/iphone-layout.yml")
        source = Path(f"{UI}/{UI}.swift")
        self.update(str(source), source.read_text().replace("Continue After Failure", "Another behavior") + "\n")
        _, _, ui = self.route()
        self.assertEqual(self.unit_selection, {"iWatchTests"})
        self.assertEqual(ui, {"iWatchUITests"})

    def test_optional_layout_remains_full_on_weekly_or_manual_override(self):
        self.update(".github/workflows/iphone-layout.yml")
        self.assertEqual(self.route("--full-ui"), ("true", "true", {"iWatchUITests"}))
        self.assertEqual(self.unit_selection, {"iWatchTests"})

    def test_docs_only(self):
        self.update("AGENTS.md")
        self.update("Docs/DEVELOPMENT_WORKFLOW.md")
        self.assertEqual(self.route(), ("false", "false", set()))

    def test_release_automation_and_notes_only(self):
        self.update(".github/workflows/testflight-verification.yml")
        self.update("TestFlight/WhatToTest.en-US.txt")
        self.assertEqual(self.route(), ("false", "false", set()))

    def test_selector_only(self):
        for path in (ROUTING, ".github/workflows/ios.yml", "scripts/test-ios-test-selection.py"):
            self.update(path)
        self.update("AGENTS.md")
        self.assertEqual(self.route(), ("true", "true", SMOKE | SYNC_UI))
        self.assertEqual(self.unit_selection, SYNC_UNIT)

    def test_selector_without_runner_change_keeps_smoke_route(self):
        self.update(ROUTING)
        self.assertEqual(self.route(), ("true", "false", SMOKE))

    def test_timing_wrapper_exercises_both_test_commands(self):
        self.update("scripts/time-ios-stage.sh")
        self.assertEqual(self.route(), ("true", "true", SMOKE))

    def test_cosmetic_icon(self):
        icon_start = self.icon.index("struct SettingsRowIcon: View")
        before, icon = self.icon[:icon_start], self.icon[icon_start:]
        resized = re.sub(
            r"\.frame\(width: ([0-9]+), height: [0-9]+\)",
            lambda match: f".frame(width: {int(match[1]) + 2}, height: {int(match[1]) + 2})",
            icon,
            count=1,
        )
        self.assertNotEqual(icon, resized)
        self.update(COMPONENTS, before + resized)
        self.assertEqual(self.route(), ("true", "false", SMOKE))

    def assert_settings_behavior_route(self):
        simulator, unit, ui = self.route()
        self.assertEqual((simulator, unit), ("true", "true"))
        self.assertTrue(SMOKE < ui)
        self.assertIn(f"{UI}/{UI}/testSettingsNavigation", ui)
        self.assertIn(
            f"{UI}/AccountAvatarUITests/testAdjustApplyAndRemovePhotoAtStandardAndAccessibilityTextSizes", ui
        )
        self.assertNotIn(f"{UI}/{UI}/testQuickWatchStandard", ui)
        self.assertNotIn(UI, ui)

    def test_ambiguous_component_edit_runs_settings_flows_and_units(self):
        self.update(COMPONENTS, self.icon.replace(".accessibilityHidden(true)", ".accessibilityHidden(false)"))
        self.assert_settings_behavior_route()

    def test_share_and_about_symbol_changes_with_release_notes(self):
        self.update(SETTINGS, SETTINGS_AFTER)
        self.update("TestFlight/WhatToTest.en-US.txt", "• Updated the Share iWatch and About icons in Settings.\n")
        self.assertEqual(self.route(), ("true", "false", SMOKE))

    def test_multiline_settings_row_symbol_change(self):
        settings = (ROOT / SETTINGS).read_text()
        self.update(SETTINGS, settings)
        self.commit()
        self.base = self.git("rev-parse", "HEAD").strip()
        before = 'systemImage: "bell.badge.fill"'
        self.assertIn(before, settings)
        self.update(SETTINGS, settings.replace(before, 'systemImage: "bell.badge"', 1))
        self.assertEqual(self.route(), ("true", "false", SMOKE))

    def test_symbol_changes_with_other_settings_edits_run_settings_flows_and_units(self):
        for old, new in (
            ("AppDistributionPresentation.shareText", '"New share text"'),
            ("AboutView()", "SupportView()"),
            ('"settings-about"', '"settings-info"'),
            (".foregroundStyle(Color.primary)", ".padding()"),
            ('"info.circle.fill"', "aboutSymbol"),
        ):
            with self.subTest(edit=new):
                self.update(SETTINGS, SETTINGS_AFTER.replace(old, new))
                self.assert_settings_behavior_route()

    def test_mixed_cosmetic_selector_and_behavior(self):
        self.update(ROUTING)
        self.update(COMPONENTS, self.icon.replace(".foregroundStyle(.white)", ".foregroundStyle(.black)"))
        self.update("iWatch/Features/Library/ShowsView.swift")
        self.update("iWatch/Features/MediaDetail/EpisodeView.swift")
        simulator, unit, ui = self.route()
        self.assertEqual((simulator, unit), ("true", "true"))
        self.assertTrue(SMOKE < ui)
        self.assertIn(f"{UI}/{UI}/testColdLaunchShowsAccessibility", ui)
        self.assertIn(f"{UI}/{UI}/testSeasonRetryAccessibility", ui)
        self.assertNotIn(UI, ui)

    def test_selector_and_unit_test_changes(self):
        self.update(ROUTING)
        self.update("iWatchTests/SettingsPresentationTests.swift")
        self.assertEqual(self.route(), ("true", "true", SMOKE))

    def test_unit_test_only(self):
        self.update("iWatchTests/SettingsPresentationTests.swift")
        self.assertEqual(self.route(), ("true", "true", set()))

    def test_ambiguous_path_overrides_focused_routes(self):
        self.update(ROUTING)
        self.update(SETTINGS, SETTINGS_AFTER)
        self.update("Unexpected.swift")
        self.assertEqual(self.route(), ("true", "true", {UI}))

    def test_renamed_components_get_full_coverage(self):
        Path(COMPONENTS).rename(Path(COMPONENTS).with_name("Renamed.swift"))
        self.assertEqual(self.route(), ("true", "true", {UI}))

    def test_dedicated_trakt_and_library_sync_use_focused_checks(self):
        self.update(SYNC_SOURCE)
        self.update("iWatch/Data/Remote/Trakt/TraktClient.swift")
        self.update("iWatch/Features/Settings/TraktSettingsView.swift")
        self.update("iWatchTests/TraktAuthHardeningTests.swift", "struct TraktAuthHardeningTests { } // edit\n")
        self.update("TestFlight/WhatToTest.en-US.txt")
        self.assertEqual(self.route(), ("true", "true", SYNC_UI))
        self.assertEqual(self.unit_selection, SYNC_UNIT)

    def test_shared_startup_and_schema_changes_keep_full_suites(self):
        self.update(SYNC_SOURCE)
        for other in ("iWatch/App/AppSession.swift", "iWatch/Data/Local/Records/LibraryGenerationRecord.swift"):
            with self.subTest(other=other):
                self.update(other)
                self.assertEqual(self.route(), ("true", "true", {UI}))
                self.assertEqual(self.unit_selection, {"iWatchTests"})
                Path(other).unlink()

    def test_unclassified_unit_or_ui_changes_do_not_get_the_sync_shortcut(self):
        self.update(SYNC_SOURCE)
        self.update("iWatchTests/UnclassifiedTests.swift")
        self.assertEqual(self.route(), ("true", "true", {UI}))
        self.assertEqual(self.unit_selection, {"iWatchTests"})
        Path("iWatchTests/UnclassifiedTests.swift").unlink()
        self.update("iWatchUITests/iWatchUITests.swift", (ROOT / UI / f"{UI}.swift").read_text() + "// edit\n")
        self.assertEqual(self.route(), ("true", "true", {UI}))

    def test_removal_from_sync_scope_is_not_treated_as_a_small_change(self):
        self.update(SYNC_SOURCE)
        self.commit()
        self.base = self.git("rev-parse", "HEAD").strip()
        Path(SYNC_SOURCE).rename(Path(SYNC_SOURCE).with_name("RenamedSync.swift"))
        self.assertEqual(self.route(), ("true", "true", {UI}))
        self.assertEqual(self.unit_selection, {"iWatchTests"})

    def test_full_override(self):
        self.update(SYNC_SOURCE)
        self.assertEqual(self.route("--full-ui"), ("true", "true", {UI}))
        self.assertEqual(self.unit_selection, {"iWatchTests"})


class SmokeRunnerTests(unittest.TestCase):
    """Run the workflow's actual shell block with fake test/guard tools."""
    STANDARD = f"{UI}/{UI}/testNotificationSettingsAtStandardTextSize"
    ACCESSIBILITY = f"{UI}/{UI}/testNotificationSettingsAtAccessibilityTextSize"

    def invoke(self, selectors, fail_standard=False, fail_guard=False):
        workflow=(ROOT/".github/workflows/ios.yml").read_text()
        block=workflow.split("      - name: UI tests\n",1)[1].split("      - name: Save test failure diagnostics",1)[0]
        shell=block.split("        run: |\n",1)[1]
        from textwrap import dedent
        with TemporaryDirectory() as temp:
            directory=Path(temp)
            scripts=directory/"scripts";scripts.mkdir()
            (scripts/"time-ios-stage.sh").write_bytes((ROOT/"scripts/time-ios-stage.sh").read_bytes())
            bin_=directory/"bin";bin_.mkdir()
            for name, contents in {
                "xcodebuild": '#!/bin/bash\nprintf "xcodebuild %s\\n" "$*" >> "$CALL_LOG"\nif [ "$FAIL_STANDARD" = 1 ] && [[ "$*" == *testNotificationSettingsAtStandardTextSize* ]]; then exit 9; fi\n',
                "python3": '#!/bin/bash\nprintf "guard %s\\n" "$*" >> "$CALL_LOG"\nif [ "$FAIL_GUARD" = 1 ] && [[ "$*" == *testNotificationSettingsAtStandardTextSize* ]]; then exit 7; fi\n',
            }.items():
                p=bin_/name;p.write_text(contents);p.chmod(0o755)
            log=directory/"calls"
            env={**os.environ,"UI_SELECTION":" ".join(selectors),"SIMULATOR_ID":"fake-id",
                 "CALL_LOG":str(log),"FAIL_STANDARD":"1" if fail_standard else "0",
                 "FAIL_GUARD":"1" if fail_guard else "0",
                 "PATH":str(bin_)+os.pathsep+os.environ["PATH"]}
            result=subprocess.run(["bash","-eo","pipefail","-c",dedent(shell)],cwd=directory,env=env,capture_output=True,text=True)
            return result.returncode,log.read_text().splitlines()

    def test_exact_smoke_pair_launches_standard_before_accessibility_and_verifies_both(self):
        status,calls=self.invoke([self.ACCESSIBILITY,self.STANDARD])
        self.assertEqual(status,0)
        self.assertEqual(len(calls),4)
        self.assertIn("-only-testing:"+self.STANDARD,calls[0]);self.assertNotIn(self.ACCESSIBILITY,calls[0])
        self.assertIn("work/iWatchUIStandard.xcresult",calls[0]);self.assertIn(self.STANDARD,calls[1])
        self.assertIn("-only-testing:"+self.ACCESSIBILITY,calls[2]);self.assertNotIn(self.STANDARD,calls[2])
        self.assertIn("work/iWatchUITests.xcresult",calls[2]);self.assertIn(self.ACCESSIBILITY,calls[3])

    def test_standard_failure_does_not_hide_accessibility_or_pass_job(self):
        status,calls=self.invoke([self.STANDARD,self.ACCESSIBILITY],fail_standard=True)
        self.assertNotEqual(status,0)
        self.assertEqual(len(calls),3)
        self.assertIn(self.ACCESSIBILITY,calls[1]);self.assertIn(self.ACCESSIBILITY,calls[2])

    def test_standard_result_guard_failure_is_not_masked(self):
        status,calls=self.invoke([self.STANDARD,self.ACCESSIBILITY],fail_guard=True)
        self.assertEqual(status,7);self.assertEqual(len(calls),4)
        self.assertIn(self.ACCESSIBILITY,calls[2]);self.assertIn(self.ACCESSIBILITY,calls[3])

    def test_full_and_other_focused_routes_are_not_reordered_or_split(self):
        for selectors in ([UI],[self.ACCESSIBILITY,self.STANDARD,"iWatchUITests/iWatchUITests/testAnother"]):
            status,calls=self.invoke(selectors)
            self.assertEqual(status,0);self.assertEqual(len(calls),2)
            for selector in selectors:
                self.assertIn("-only-testing:"+selector,calls[0]);self.assertIn(selector,calls[1])


if __name__ == "__main__":
    unittest.main()
