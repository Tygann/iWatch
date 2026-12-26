#!/usr/bin/env python3
"""Regression tests for iOS verification routing and workflow outputs."""

from pathlib import Path
import json
import os
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import uuid
import xml.etree.ElementTree as ET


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
            f"{UI}/{UI}/testLaunchTabsSearchAccountVisibilityStandard",
            f"{UI}/{UI}/testLaunchTabsSearchAccountVisibilityAccessibility",
            f"{UI}/{UI}/testLaunchTabsMovieCreditScenesPresentOnlyWhenKnown",
            f"{UI}/{UI}/testLaunchTabsDiscoveryWatchedPosterBadgesUpdateFromHistory",
            f"{UI}/{UI}/testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationStandard",
            f"{UI}/{UI}/testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationAccessibility",
        })

    def test_search_account_layout_checks_exercise_foreground_resume(self):
        source = (ROOT / UI / "iWatchUITests.swift").read_text()
        helper = source.split("private func verifySearchAccountVisibility(accessibility: Bool)", 1)[1]
        self.assertIn('XCUIApplication(bundleIdentifier: "com.apple.Preferences")', helper)
        self.assertIn("otherApp.activate()", helper)
        self.assertIn("app.activate()", helper)
        self.assertIn("Returning must preserve the active search", helper)
        self.assertIn("previousGeneration", helper)
        self.assertIn('value BEGINSWITH %@ AND value != %@', helper)
        self.assertIn("waitForExpectations(timeout: 8)", helper)
        self.assertIn("Settings must open after returning to active Duo search", helper)

    def test_credit_and_watched_layout_cases_keep_appearance_and_contrast_coverage(self):
        workflow = (ROOT / ".github/workflows/iphone-layout.yml").read_text()
        source = (ROOT / UI / "iWatchUITests.swift").read_text()
        for name in ("testLaunchTabsMovieCreditScenesPresentOnlyWhenKnown",
                     "testLaunchTabsDiscoveryWatchedPosterBadgesUpdateFromHistory"):
            self.assertIn(f"iWatchUITests/iWatchUITests/{name}", workflow)
        self.assertIn('[("light", false), ("dark", false), ("dark", true)]', source)
        self.assertIn("work/Visual.xcresult", workflow)
        self.assertIn("visual_tests[@]", workflow)
        self.assertIn("watchedGlyphContrast", source)
        self.assertIn("UITEST_POSTER_BADGE_ACCESSIBILITY", source)
        self.assertIn("detail-metadata-strip", source)
        self.assertIn('XCTAssertFalse(indicator.exists)', source)

    def test_browse_crossfade_recording_is_bounded_and_preserves_layout_cases(self):
        workflow = (ROOT / ".github/workflows/iphone-layout.yml").read_text()
        for name in (
            "testQuickWatchStandard", "testQuickWatchAccessibility",
            "testLaunchTabsSearchAccountVisibilityStandard", "testLaunchTabsSearchAccountVisibilityAccessibility",
            "testLaunchTabsMovieCreditScenesPresentOnlyWhenKnown",
            "testLaunchTabsDiscoveryWatchedPosterBadgesUpdateFromHistory",
            "testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationStandard",
            "testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationAccessibility",
        ):
            self.assertIn(f"iWatchUITests/iWatchUITests/{name}", workflow)
        self.assertIn("recordVideo --codec=h264", workflow)
        self.assertIn("UITEST_SEARCH_ACCOUNT UITEST_BROWSE_LIST_TRANSITIONS", workflow)
        self.assertIn("MAX_VIDEO_BYTES=41943040", workflow)
        self.assertIn("STOP_VIDEO_BYTES=33554432", workflow)
        self.assertIn("display=(--display=1)", workflow)
        self.assertIn('recordVideo --codec=h264 "${display[@]}"', workflow)
        self.assertIn("Export Browse transition test attachments", workflow)
        self.assertIn("browse-transition-diagnostics-", workflow)
        self.assertIn("work/browse-transition-proof/standard/*.png", workflow)
        self.assertIn("work/browse-transition-proof/accessibility/*.png", workflow)
        self.assertIn('if [ ! -s "$video" ] || [ -f "$limit" ]; then', workflow)
        self.assertIn("MAX_VIDEO_SECONDS=240", workflow)
        self.assertIn("retention-days: 1", workflow)
        self.assertIn("trap stop_recording EXIT", workflow)
        self.assertIn("work/BrowseStandard.xcresult", workflow)
        self.assertIn("work/BrowseAccessibility.xcresult", workflow)
        self.assertIn("BROWSE_RECORDING_START", workflow)
        self.assertIn("BROWSE_RECORDING_END", workflow)
        source = (ROOT / UI / "iWatchUITests.swift").read_text()
        helper = source.split("private func verifyBrowseListNavigation(accessibility: Bool)", 1)[1]
        for phase in ("route-start", "push-start", "push-settled", "cancel-swipe-start",
                      "cancel-swipe-released", "cancel-swipe-settled", "complete-swipe-start",
                      "complete-swipe-released", "complete-swipe-settled",
                      "repeat-push-start", "repeat-push-settled", "back-start", "back-settled", "route-end"):
            self.assertIn(f'mark("{phase}")', helper)
        self.assertIn("BROWSE_RETURN_FAILURE", helper)
        self.assertIn('assertReturn("complete-swipe")', helper)
        self.assertIn('assertReturn("back")', helper)
        self.assertIn("XCTAssertTrue(returned, title)", helper)
        self.assertIn("XCTAssertTrue(destination.waitForNonExistence(timeout: 5), title)", helper)
        category = (ROOT / "iWatch/Features/Browse/CategoryView.swift").read_text()
        self.assertIn("UITEST_BROWSE_DISCOVERY_RECOVERY", category)
        self.assertIn("UITEST_BROWSE_LIST_TRANSITIONS", category)
        self.assertIn("self.init(kind: kind, loadCollection:", category)
        self.assertIn("func loadPending()", category)
        self.assertIn("func retry(_ collection:", category)

    def test_browse_fade_uses_only_the_native_route_pair(self):
        search = (ROOT / "iWatch/Features/Browse/SearchView.swift").read_text()
        bridge = (ROOT / "iWatch/Features/Browse/BrowseListTransitionBridge.swift").read_text()
        native_tests = (ROOT / "iWatchTests/BrowseListTransitionBridgeTests.swift").read_text()
        self.assertIn(".navigationDestination(item: $browseRoute)", search)
        self.assertIn("guard browseRoute == nil", search)
        self.assertIn("browseTransition.arm(routeID: route.id)", search)
        self.assertEqual(search.count("BrowseListTransitionReader(bridge:"), 1)
        self.assertNotIn(".fullScreenCover", search)
        self.assertNotIn(".navigationTransition(.crossFade)", search)
        self.assertIn("fromVC === origin", bridge)
        self.assertIn("fromVC === destination, toVC === origin", bridge)
        self.assertIn("!interactivePop(navigationController)", bridge)
        self.assertIn("navigation.interactivePopGestureRecognizer", bridge)
        self.assertIn("navigation.interactiveContentPopGestureRecognizer", bridge)
        self.assertIn("navigation.delegate === self", bridge)
        self.assertIn("navigation.delegate = originalDelegate", bridge)
        self.assertNotIn(".isEnabled =", bridge)
        self.assertNotIn("fullScreenCover", bridge)
        self.assertNotIn("CGAffineTransform", bridge)
        for name in ("onlyMatchedNoninteractivePairFadesAndNativeSwipeIsForwarded",
                     "reduceMotionAndInterruptedRouteUseOriginalDelegate",
                     "completeNativePopAndReaderTeardownRestoreDelegateWithoutStealingReplacement",
                     "nestedDelegateCanTemporarilyOwnStackWithoutLosingForwarding",
                     "unusedArmExpiresAndRestoresTheOriginalDelegate",
                     "forwardsOriginalOrientationPreference"):
            self.assertIn(f"func {name}(", native_tests)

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
            f"{UI}/{UI}/testLaunchTabsSearchAccountVisibilityStandard",
            f"{UI}/{UI}/testLaunchTabsSearchAccountVisibilityAccessibility",
            f"{UI}/{UI}/testLaunchTabsMovieCreditScenesPresentOnlyWhenKnown",
            f"{UI}/{UI}/testLaunchTabsDiscoveryWatchedPosterBadgesUpdateFromHistory",
            f"{UI}/{UI}/testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationStandard",
            f"{UI}/{UI}/testLaunchTabsBrowseListCrossfadeKeepsNativeNavigationAccessibility",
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


class AppleVerificationPlanTests(unittest.TestCase):
    """Keep Apple test actions explicit and equivalent to existing required coverage."""

    SCHEMES = ROOT / "iWatch.xcodeproj/xcshareddata/xcschemes"
    FULL_PLAN = "iWatchFullVerification.xctestplan"
    LAYOUT_PLAN = "iWatchLayoutVerification.xctestplan"

    def test_cloud_scheme_references_both_plans_without_replacing_main_scheme(self):
        existing = ET.parse(self.SCHEMES / "iWatch.xcscheme").getroot()
        self.assertEqual(
            {ref.attrib["BlueprintName"] for ref in existing.findall("./TestAction/Testables/TestableReference/BuildableReference")},
            {"iWatchTests", "iWatchUITests"},
        )
        cloud = ET.parse(self.SCHEMES / "iWatch Cloud Verification.xcscheme").getroot()
        action = cloud.find("./TestAction")
        self.assertEqual(action.attrib["buildConfiguration"], "Debug")
        self.assertIsNone(action.find("./Testables"))
        plans = action.findall("./TestPlans/TestPlanReference")
        self.assertEqual(
            {ref.attrib["reference"] for ref in plans},
            {f"container:{self.FULL_PLAN}", f"container:{self.LAYOUT_PLAN}"},
        )
        self.assertEqual(
            [ref.attrib["reference"] for ref in plans if ref.attrib.get("default") == "YES"],
            [f"container:{self.FULL_PLAN}"],
        )
        entry = cloud.find("./BuildAction/BuildActionEntries/BuildActionEntry")
        self.assertEqual(entry.attrib["buildForTesting"], "YES")
        self.assertEqual(entry.attrib["buildForArchiving"], "NO")
        self.assertEqual(entry.find("./BuildableReference").attrib["BlueprintName"], "iWatch")

    def plan_targets(self, name):
        plan = json.loads((ROOT / name).read_text())
        self.assertEqual(plan["version"], 1)
        self.assertEqual(len(plan["configurations"]), 1)
        uuid.UUID(plan["configurations"][0]["id"])
        self.assertEqual(plan["configurations"][0]["options"], {})
        self.assertEqual(plan["defaultOptions"], {})
        existing = ET.parse(self.SCHEMES / "iWatch.xcscheme").getroot()
        refs = {ref.attrib["BlueprintName"]: ref.attrib
                for ref in existing.findall("./TestAction/Testables/TestableReference/BuildableReference")}
        project = (ROOT / "iWatch.xcodeproj/project.pbxproj").read_text()
        targets = {}
        for test in plan["testTargets"]:
            target = test["target"]
            name = target["name"]
            self.assertNotIn(name, targets)
            self.assertEqual(target["identifier"], refs[name]["BlueprintIdentifier"])
            self.assertEqual(target["containerPath"], refs[name]["ReferencedContainer"])
            self.assertIn(f"{target['identifier']} /* {name} */ = {{", project)
            # No parallel clones, exclusions, disabled targets or retry policy.
            self.assertIs(test.get("parallelizable", False), False)
            self.assertNotIn("skippedTests", test)
            self.assertNotIn("enabled", test)
            targets[name] = test
        return targets

    def test_full_plan_runs_every_test_from_both_targets(self):
        targets = self.plan_targets(self.FULL_PLAN)
        self.assertEqual(set(targets), {"iWatchTests", "iWatchUITests"})
        for entry in targets.values():
            self.assertNotIn("selectedTests", entry)

    def test_layout_plan_matches_exact_workflow_cases(self):
        targets = self.plan_targets(self.LAYOUT_PLAN)
        self.assertEqual(set(targets), {"iWatchUITests"})
        workflow = (ROOT / ".github/workflows/iphone-layout.yml").read_text()
        # Preserve the four existing layout cases AND the two independently
        # selected visual cases. Apple may run just the Duo layout action;
        # the regular full-suite action covers all six without duplication.
        arrays = [workflow.split(marker, 1)[1].split(")", 1)[0]
                  for marker in ("tests=(\n", "visual_tests=(\n")]
        selectors = [line.strip().split("/") for array in arrays for line in array.splitlines() if line.strip()]
        self.assertTrue(all(len(parts) == 3 and parts[0] == UI for parts in selectors))
        expected = {f"{suite}/{method}()" for _, suite, method in selectors}
        actual = targets[UI]["selectedTests"]
        self.assertEqual(len(actual), len(set(actual)))
        self.assertEqual(set(actual), expected)
        for _, suite, method in selectors:
            self.assertIn(f"func {method}(", (ROOT / UI / f"{suite}.swift").read_text())


if __name__ == "__main__":
    unittest.main()
