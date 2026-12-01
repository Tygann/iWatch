#!/usr/bin/env python3
"""Select iWatch simulator verification from the paths in a Git diff."""

import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess


UI_TARGET = "iWatchUITests"
UI_SOURCE = Path("iWatchUITests/iWatchUITests.swift")
TIMING_WRAPPER = "scripts/time-ios-stage.sh"
SELECTOR_FILES = {
    ".github/workflows/ios.yml",
    "scripts/select-ios-tests.py",
    "scripts/test-ios-test-selection.py",
    TIMING_WRAPPER,
}
SETTINGS_COMPONENTS = "iWatch/DesignSystem/SettingsComponents.swift"
SETTINGS_VIEW = "iWatch/Features/Settings/SettingsView.swift"
SETTINGS_SMOKE = (
    f"{UI_TARGET}/{UI_TARGET}/testNotificationSettingsAtStandardTextSize",
    f"{UI_TARGET}/{UI_TARGET}/testNotificationSettingsAtAccessibilityTextSize",
)
SETTINGS_AVATAR = f"{UI_TARGET}/AccountAvatarUITests/testAdjustApplyAndRemovePhotoAtStandardAndAccessibilityTextSizes"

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
    unit: bool = False
    ui: tuple[str, ...] = ()
    reason: str = "Only documentation changed or there is no diff."

    @property
    def simulator(self):
        return self.unit or bool(self.ui)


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


def documentation(path):
    return path == "AGENTS.md" or path.startswith("Docs/") and path.endswith(".md")


RELEASE_AUTOMATION_FILES = {
    ".github/workflows/testflight-verification.yml",
    "TestFlight/WhatToTest.en-US.txt",
}


def select(paths, full_ui=False, cosmetic_icons=frozenset()):
    if full_ui:
        return Selection(True, (UI_TARGET,), "Full verification requested by a scheduled or manual run.")

    unit = False
    ui = set()
    prefixes = set()
    for path in paths:
        if documentation(path) or path in RELEASE_AUTOMATION_FILES:
            continue
        if path == TIMING_WRAPPER:
            # Exercise the wrapper on both test commands when it changes.
            unit = True
        if path in SELECTOR_FILES or path in cosmetic_icons:
            ui.update(SETTINGS_SMOKE)
            continue
        unit = True
        if path.startswith("iWatchTests/"):
            continue
        for roots, tests in UI_GROUPS:
            if any(path == root or (root.endswith("/") and path.startswith(root)) for root in roots):
                prefixes.update(tests)
                if SETTINGS_COMPONENTS in roots:
                    ui.add(SETTINGS_AVATAR)
                break
        else:
            return Selection(True, (UI_TARGET,), "The diff includes shared or unmapped paths.")

    if prefixes:
        methods = set(re.findall(r"^    func (test\w+)\(", UI_SOURCE.read_text(), re.MULTILINE))
        unmatched = sorted(prefix for prefix in prefixes if not any(m.startswith(prefix) for m in methods))
        if unmatched:
            raise SystemExit("UI test prefixes without matches: " + ", ".join(unmatched))
        ui.update(f"{UI_TARGET}/{UI_TARGET}/{name}" for name in methods if name.startswith(tuple(prefixes)))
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
        summary.write(f"- Unit tests: {'Full suite' if selection.unit else 'Skipped'}\n")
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
    selection = select(paths, args.full_ui, cosmetic_icons)
    with args.outputs.open("a") as outputs:
        outputs.write(f"simulator={str(selection.simulator).lower()}\n")
        outputs.write(f"unit-tests={str(selection.unit).lower()}\n")
        outputs.write("ui-selection=" + " ".join(selection.ui) + "\n")
    if args.summary:
        write_summary(args.summary, selection)
    print("Simulator verification:", "enabled" if selection.simulator else "skipped")
    print("Unit tests:", "full suite" if selection.unit else "skipped")
    print("UI selection:", ", ".join(selection.ui) or "none")


if __name__ == "__main__":
    main()
