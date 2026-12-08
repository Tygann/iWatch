#!/usr/bin/env python3
"""Select iWatch simulator verification from the paths in a Git diff."""

import argparse
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess


UNIT_TARGET = "iWatchTests"
UI_TARGET = "iWatchUITests"
UI_SOURCE = Path("iWatchUITests/iWatchUITests.swift")
TIMING_WRAPPER = "scripts/time-ios-stage.sh"
SELECTOR_FILES = {
    ".github/workflows/ios.yml",
    "scripts/select-ios-tests.py",
    "scripts/test-ios-test-selection.py",
    TIMING_WRAPPER,
    "scripts/verify-xcresult-tests.py",
    "scripts/test-verify-xcresult-tests.py",
    "scripts/observe-ios-verification-reuse.py",
    "scripts/test-ios-verification-reuse.py",
}
LAYOUT_WORKFLOW = ".github/workflows/iphone-layout.yml"
LAYOUT_SMOKE_METHODS = ("testQuickWatchStandard", "testQuickWatchAccessibility")
QUICK_WATCH_HELPER = re.compile(
    r"^    private func verifyQuickWatch\(accessibility: Bool\) \{\n(?:(?!^    \}).*\n)+^    \}\n",
    re.MULTILINE,
)

SEARCH_VIEW = "iWatch/Features/Browse/SearchView.swift"
SEARCH_SMOKE_METHOD = "testLaunchTabsAndMovieDetail"
SEARCH_HEADING = re.compile(
    r'^                            Text\("Search"\)\n'
    r'                                \.font\(\.(?:largeTitle|title|title2|title3)\.bold\(\)\)\n'
    r'                                \.accessibilityAddTraits\(\.isHeader\)\n'
    r'                                \.accessibilityIdentifier\("search-browse-heading"\)\n'
    r'                                \.padding\(\.horizontal(?:, [0-9]{1,2})?\)\n',
    re.MULTILINE,
)
SEARCH_SMOKE = re.compile(
    r"^    func testLaunchTabsAndMovieDetail\(\) throws \{\n"
    r"(?:(?!^    \}).*\n)*?"
    r"^        searchTab\.tap\(\)\n"
    r"(?P<checks>(?:(?!^    \}).*\n)+)"
    r"^    \}\n",
    re.MULTILINE,
)
# Only optional layout diagnostics/assertions may be added or removed. Keep
# the rest of this shared test, including the existing Search assertions,
# unchanged. Significant test changes remain on the full route.
SEARCH_LAYOUT_ASSERTIONS = re.compile(
    r'^        (?:capture\(app, "Search layout [A-Za-z0-9 -]+"\)'
    r'|XCTAssertTrue\(browseHeading\.isHittable\))\n',
    re.MULTILINE,
)

SETTINGS_COMPONENTS = "iWatch/DesignSystem/SettingsComponents.swift"
SETTINGS_VIEW = "iWatch/Features/Settings/SettingsView.swift"
SETTINGS_SMOKE = (
    f"{UI_TARGET}/{UI_TARGET}/testNotificationSettingsAtStandardTextSize",
    f"{UI_TARGET}/{UI_TARGET}/testNotificationSettingsAtAccessibilityTextSize",
)
SETTINGS_AVATAR = f"{UI_TARGET}/AccountAvatarUITests/testAdjustApplyAndRemovePhotoAtStandardAndAccessibilityTextSizes"

# Only files dedicated to Trakt/library sync may narrow this route. Keep
# shared startup/session code, schemas, and unclassified tests on the broad path.
SYNC_FILES = {
    "iWatch/Data/Repositories/SyncRepository.swift",
    "iWatch/Features/Settings/LibrarySettingsView.swift",
    "iWatch/Features/Settings/SyncDiagnosticsView.swift",
    "iWatch/Features/Settings/SyncSettingsFixtures.swift",
    "iWatch/Features/Settings/SyncSettingsPresentation.swift",
    "iWatch/Features/Settings/TraktPendingChangesView.swift",
    "iWatch/Features/Settings/TraktSettingsView.swift",
    "iWatch/Platform/Services/TraktLinkStore.swift",
}
SYNC_UNIT_SUITES = (
    "ContentRecoveryTests", "FoundationRewriteTests", "LibraryPreviewTests",
    "MetadataRetentionTests", "SettingsPresentationTests", "StartupRecoveryTests",
    "TraktAuthHardeningTests",
)
SYNC_UI_PREFIXES = ("testSync", "testTrakt", "testLibraryStartupRecovery", "testWatchlistMovieMenu")
ROUTING_EXECUTION_FILES = {".github/workflows/ios.yml", "scripts/select-ios-tests.py"}

# Match only literal styles on SettingsRowIcon. Keep identifiers, calls, and
# accessibility semantics intact when comparing the two source revisions.
ICON_STYLES = (
    r"            \.font\(\.system\(size: [0-9.]+, weight: \.(?:regular|medium|semibold|bold)\)\)",
    r"            \.foregroundStyle\(\.(?:white|black)\)",
    r"            \.frame\(width: [0-9.]+, height: [0-9.]+\)",
    r"            \.background\(tint\.gradient, in: RoundedRectangle\(cornerRadius: [0-9.]+\)\)",
)
# Match the two literal SettingsNavigationLabel forms used in SettingsView.
# Keep the title, tint, detail, and surrounding source intact.
SYMBOL_LITERAL = r'"[A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*"'
SETTINGS_ROW_SYMBOL = re.compile(
    r'^([ \t]+SettingsNavigationLabel\(title: "[^"\\\n]+", systemImage: )'
    + SYMBOL_LITERAL
    + r'(, tint: \.[A-Za-z]+\)$)'
    + r'|^([ \t]+SettingsNavigationLabel\(\n[ \t]+title: "[^"\\\n]+",\n[ \t]+systemImage: )'
    + SYMBOL_LITERAL
    + r'(,\n[ \t]+tint: \.[A-Za-z]+,\n[ \t]+detail: [A-Za-z]+[ \t]*\n[ \t]+\)$)',
    re.MULTILINE,
)
UI_GROUPS = (
    (
        (
            "iWatch/Features/Settings/",
            "iWatch/Platform/Notifications/",
            SETTINGS_COMPONENTS,
        ),
        (
            "testSettingsNavigation", "testStartPage", "testNotificationSettings",
            "testSync", "testTrakt", "testGuestAccount", "testSignedInAccount",
            "testSupport", "testReferenceGallery", "testAbout",
        ),
    ),
    (
        ("iWatch/Features/Library/",),
        (
            "testQuickWatch", "testContinueWatching", "testSavedShows", "testColdLaunch",
            "testShowCollection", "testWatchlist", "testRetainedLibraryError", "testLibraryStartupRecovery",
        ),
    ),
    (
        ("iWatch/Features/Browse/", "iWatch/Features/MediaDetail/"),
        (
            "testLaunchTabs", "testQuickWatch", "testCachedSeason", "testSeasonRetry",
            "testWatchlist",
        ),
    ),
)


@dataclass(frozen=True)
class Selection:
    unit: tuple[str, ...] = ()
    ui: tuple[str, ...] = ()
    reason: str = "Only documentation changed or there is no diff."

    @property
    def simulator(self):
        return bool(self.unit or self.ui)


def normalize_icon_styles(source):
    lines = source.splitlines(keepends=True)
    try:
        start = lines.index("struct SettingsRowIcon: View {\n")
        end = lines.index("}\n", start)
    except ValueError:
        return source
    for index in range(start + 1, end):
        for pattern in ICON_STYLES:
            if re.fullmatch(pattern + r"\n", lines[index]):
                lines[index] = pattern
                break
    return "".join(lines)


def normalize_settings_row_symbols(source):
    return SETTINGS_ROW_SYMBOL.sub(r'\1\3"<symbol>"\2\4', source)


COSMETIC_SETTINGS_FILES = {
    SETTINGS_COMPONENTS: normalize_icon_styles,
    SETTINGS_VIEW: normalize_settings_row_symbols,
}


def cosmetic_icon_change(base, head, path):
    versions = [
        subprocess.run(
            ["git", "show", f"{ref}:{path}"],
            capture_output=True, text=True, check=False,
        )
        for ref in (base, head)
    ]
    if any(version.returncode for version in versions):
        return False
    before, after = (version.stdout for version in versions)
    normalize = COSMETIC_SETTINGS_FILES[path]
    return before != after and normalize(before) == normalize(after)


def quick_watch_fixture_only(base, head):
    # This one named helper is exercised by both Quick Watch UI checks. Compare
    # all other text byte-for-byte. Ambiguous structure stays on the full route.
    def normalized(revision):
        contents = subprocess.run(
            ["git", "show", f"{revision}:{UI_SOURCE.as_posix()}"],
            capture_output=True, text=True, check=False,
        )
        if contents.returncode:
            return None
        source, count = QUICK_WATCH_HELPER.subn("<quick-watch-fixture>\n", contents.stdout)
        if count != 1 or not all(f"func {test}(" in source for test in LAYOUT_SMOKE_METHODS):
            return None
        return source

    before, after = normalized(base), normalized(head)
    return before is not None and before == after


def normalize_search_heading(source):
    normalized, count = SEARCH_HEADING.subn("<search-heading-visuals>\n", source)
    return normalized if count == 1 else None


def normalize_search_smoke(source):
    matches = list(SEARCH_SMOKE.finditer(source))
    if len(matches) != 1:
        return None
    checks = matches[0]
    start, end = checks.span("checks")
    return source[:start] + SEARCH_LAYOUT_ASSERTIONS.sub("", checks["checks"]) + source[end:]


def exact_visual_diff(base, head, path, normalize: Callable[[str], str | None]):
    revisions = [
        subprocess.run(["git", "show", f"{ref}:{path}"], capture_output=True, text=True, check=False)
        for ref in (base, head)
    ]
    if any(revision.returncode for revision in revisions):
        return False
    before, after = (revision.stdout for revision in revisions)
    normalized = normalize(before)
    return before != after and normalized is not None and normalized == normalize(after)


def documentation(path):
    return path == "AGENTS.md" or path.startswith("Docs/") and path.endswith(".md")


RELEASE_AUTOMATION_FILES = {
    ".github/workflows/testflight-verification.yml",
    "TestFlight/WhatToTest.en-US.txt",
}


def ui_tests(prefixes):
    methods = set(re.findall(r"^    func (test\w+)\(", UI_SOURCE.read_text(), re.MULTILINE))
    unmatched = sorted(prefix for prefix in prefixes if not any(m.startswith(prefix) for m in methods))
    if unmatched:
        raise SystemExit("UI test prefixes without matches: " + ", ".join(unmatched))
    return {f"{UI_TARGET}/{UI_TARGET}/{name}" for name in methods if name.startswith(tuple(prefixes))}


def sync_path(path):
    return (
        path in SYNC_FILES
        or path.startswith("iWatch/Data/Remote/Trakt/") and path.endswith(".swift")
        or path in {f"{UNIT_TARGET}/{name}.swift" for name in SYNC_UNIT_SUITES}
    )


def focused_sync(reason, extra_ui=()):
    for name in SYNC_UNIT_SUITES:
        contents = Path(f"{UNIT_TARGET}/{name}.swift").read_text()
        if not re.search(rf"^\s*(?:struct|(?:final )?class) {name}\b", contents, re.MULTILINE):
            raise SystemExit(f"Missing focused sync unit suite: {name}")
    return Selection(
        tuple(f"{UNIT_TARGET}/{name}" for name in SYNC_UNIT_SUITES),
        tuple(sorted(ui_tests(SYNC_UI_PREFIXES) | set(extra_ui))),
        reason,
    )


def select(paths, full_ui=False, cosmetic_icons=frozenset(), removed_or_renamed=False, quick_watch_only=False,
           search_visual_files=frozenset()):
    if full_ui:
        return Selection((UNIT_TARGET,), (UI_TARGET,), "Full verification requested by a scheduled or manual run.")

    substantive = {path for path in paths if not documentation(path) and path not in RELEASE_AUTOMATION_FILES}
    if substantive and not removed_or_renamed:
        layout_files = {LAYOUT_WORKFLOW, UI_SOURCE.as_posix()}
        if substantive <= layout_files and (UI_SOURCE.as_posix() not in substantive or quick_watch_only):
            # Do not infer Duo correctness from this required iPhone runner.
            source = UI_SOURCE.read_text()
            if all(f"func {test}(" in source for test in LAYOUT_SMOKE_METHODS):
                return Selection(ui=tuple(f"{UI_TARGET}/{UI_TARGET}/{test}" for test in LAYOUT_SMOKE_METHODS),
                                 reason="Only the optional layout workflow or its named Quick Watch fixture changed.")
        if substantive <= search_visual_files:
            return Selection(
                ui=(f"{UI_TARGET}/{UI_TARGET}/{SEARCH_SMOKE_METHOD}",),
                reason="Only allowlisted Search heading styles or its matching layout assertions changed.",
            )
        if all(map(sync_path, substantive)) and any(not path.startswith(UNIT_TARGET + "/") for path in substantive):
            return focused_sync("The change is confined to Trakt or library sync.")
        # Exercise real focused unit selectors as well as UI selectors on the
        # workflow change that connects them. Later selector-only edits still smoke-test.
        if ROUTING_EXECUTION_FILES <= substantive <= SELECTOR_FILES:
            return focused_sync("Verification routing and its runner changed; exercise focused selectors and the smoke pair.", SETTINGS_SMOKE)

    if SEARCH_VIEW in substantive:
        return Selection((UNIT_TARGET,), (UI_TARGET,), "The Search diff is not a standalone allowlisted visual change.")

    unit = ()
    ui = set()
    prefixes = set()
    for path in paths:
        if documentation(path) or path in RELEASE_AUTOMATION_FILES:
            continue
        if path in {TIMING_WRAPPER, "scripts/verify-xcresult-tests.py"}:
            # Exercise the wrapper on both test commands when it changes.
            unit = (UNIT_TARGET,)
        if path in SELECTOR_FILES or path in cosmetic_icons:
            ui.update(SETTINGS_SMOKE)
            continue
        unit = (UNIT_TARGET,)
        if path.startswith("iWatchTests/"):
            continue
        for roots, tests in UI_GROUPS:
            if any(path == root or (root.endswith("/") and path.startswith(root)) for root in roots):
                prefixes.update(tests)
                if SETTINGS_COMPONENTS in roots:
                    ui.add(SETTINGS_AVATAR)
                break
        else:
            return Selection((UNIT_TARGET,), (UI_TARGET,), "The diff includes shared or unmapped paths.")

    if prefixes:
        ui.update(ui_tests(prefixes))
    if prefixes:
        reason = "The diff touches mapped app behavior. Any selected smoke checks are included."
    elif unit and ui:
        reason = "The diff needs unit tests and smoke checks to verify the changed test or CI code."
    elif unit:
        reason = "Only unit-test files changed."
    elif ui:
        reasons = []
        if any(path in SELECTOR_FILES for path in paths):
            reasons.append("Verification routing or reporting changed.")
        if cosmetic_icons:
            reasons.append("The Settings row icon diff is limited to allowlisted styles or SF Symbol names.")
        reason = " ".join(reasons)
    else:
        return Selection()
    return Selection(unit, tuple(sorted(ui)), reason)


def write_summary(path, selection):
    if selection.ui == (UI_TARGET,):
        tier = "Full"
    elif selection.unit:
        tier = "Focused" if selection.ui else "Unit only"
    else:
        tier = "Smoke" if selection.ui else "Linux only"

    with path.open("a") as summary:
        summary.write(f"## iOS verification plan\n\n**Tier** {tier}\n\n{selection.reason}\n\n")
        units = "Full suite" if selection.unit == (UNIT_TARGET,) else ", ".join(f"`{suite}`" for suite in selection.unit) or "Skipped"
        summary.write(f"- Unit tests: {units}\n")
        summary.write(f"- UI tests: {'Full suite' if tier == 'Full' else len(selection.ui)}\n")
        if selection.ui and tier != "Full":
            for test in selection.ui:
                summary.write(f"  - `{test}`\n")
        summary.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base")
    parser.add_argument("head")
    parser.add_argument("--full-ui", action="store_true")
    parser.add_argument("--outputs", required=True, type=Path)
    parser.add_argument("--summary", type=Path)
    args = parser.parse_args()

    changed = subprocess.check_output(
        ["git", "diff", "--name-only", "--no-renames", "-z", args.base, args.head, "--"]
    )
    paths = [path.decode(errors="surrogateescape") for path in changed.split(b"\0") if path]
    cosmetic_icons = {
        path for path in paths
        if path in COSMETIC_SETTINGS_FILES and cosmetic_icon_change(args.base, args.head, path)
    }
    deleted = subprocess.check_output(
        ["git", "diff", "--name-only", "--diff-filter=D", "--no-renames", "-z", args.base, args.head, "--"]
    )
    search_visual_files = {
        path for path, normalize in (
            (SEARCH_VIEW, normalize_search_heading),
            (UI_SOURCE.as_posix(), normalize_search_smoke),
        )
        if path in paths and exact_visual_diff(args.base, args.head, path, normalize)
    }
    selection = select(paths, args.full_ui, cosmetic_icons, removed_or_renamed=bool(deleted),
                       quick_watch_only=UI_SOURCE.as_posix() in paths and quick_watch_fixture_only(args.base, args.head),
                       search_visual_files=search_visual_files)
    with args.outputs.open("a") as outputs:
        outputs.write(f"simulator={str(selection.simulator).lower()}\n")
        outputs.write(f"unit-tests={str(bool(selection.unit)).lower()}\n")
        outputs.write("unit-selection=" + " ".join(selection.unit) + "\n")
        outputs.write("ui-selection=" + " ".join(selection.ui) + "\n")
    if args.summary:
        write_summary(args.summary, selection)
    print("Simulator verification:", "enabled" if selection.simulator else "skipped")
    print("Unit selection:", ", ".join(selection.unit) or "none")
    print("UI selection:", ", ".join(selection.ui) or "none")


if __name__ == "__main__":
    main()
