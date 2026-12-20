#!/usr/bin/env python3
"""Regression tests for Xcode result validation, without macOS."""

import importlib.util
from pathlib import Path
import unittest


spec = importlib.util.spec_from_file_location(
    "verify_xcresult", Path(__file__).with_name("verify-xcresult-tests.py"))
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def node(kind, name, *children, **extra):
    return dict(nodeType=kind, name=name, children=list(children), **extra)


def report(*bundles):
    return {"testNodes": [node("Test Plan", "iWatch", *bundles)]}


class ResultTests(unittest.TestCase):
    def test_swift_testing_execution_with_empty_xctest_sibling(self):
        empty = node("Test Suite", "Selected tests", result="Passed")
        suite = node("Test Suite", "Sync", node("Test Case", "runs(_:)", result="Passed",
                     nodeIdentifierURL="test://com.apple.xcode/iWatch/iWatchTests/Sync/runs(_:)"))
        paths = guard.executed_paths(report(node("Unit test bundle", "iWatchTests", empty, suite)))
        self.assertEqual(paths, {("iWatchTests", "Sync", "runs")})
        self.assertEqual(guard.missing_selectors(paths, ["iWatchTests", "iWatchTests/Sync"]), [])
        self.assertEqual(guard.missing_selectors(paths, ["iWatchTests/Missing"]), ["iWatchTests/Missing"])

    def test_every_specific_ui_selector_must_execute(self):
        suite = node("Test Suite", "SettingsTests",
                     node("Test Case", "testDark()", result="Passed", nodeIdentifier="SettingsTests/testDark()"),
                     node("Test Case", "testLight()", result="Skipped"))
        paths = guard.executed_paths(report(node("UI test bundle", "iWatchUITests.xctest", suite)))
        self.assertEqual(guard.missing_selectors(paths, [
            "iWatchUITests/SettingsTests/testDark", "iWatchUITests/SettingsTests/testLight",
        ]), ["iWatchUITests/SettingsTests/testLight"])

    def test_empty_or_skipped_does_not_satisfy_full_target(self):
        suite = node("Test Suite", "Sync", node("Test Case", "skip()", result="Skipped"), result="Passed")
        paths = guard.executed_paths(report(node("Unit test bundle", "iWatchTests", suite)))
        self.assertEqual(paths, set())
        self.assertEqual(guard.missing_selectors(paths, ["iWatchTests"]), ["iWatchTests"])

    def test_wrong_target_cannot_satisfy_matching_suite(self):
        paths = guard.executed_paths(report(node("Unit test bundle", "OtherTests",
            node("Test Suite", "Sync", node("Test Case", "test()", result="Expected Failure")))))
        self.assertEqual(guard.missing_selectors(paths, ["iWatchTests/Sync", "OtherTests/Sync"]),
                         ["iWatchTests/Sync"])

    def test_conflicting_url_target_cannot_fall_back_to_relative_identifier(self):
        case = node("Test Case", "testDark()", result="Passed",
                    nodeIdentifier="SettingsTests/testDark()",
                    nodeIdentifierURL="test://com.apple.xcode/iWatch/OtherTests/SettingsTests/testDark()")
        paths = guard.executed_paths(report(node("UI test bundle", "iWatchUITests", case)))
        self.assertEqual(paths, set())

    def test_matching_prefix_must_end_at_component_boundary(self):
        paths = {("iWatchTests", "SyncTestsLonger", "testOther")}
        self.assertEqual(guard.missing_selectors(paths, ["iWatchTests/SyncTests"]),
                         ["iWatchTests/SyncTests"])

    def test_xctest_qualified_suite_is_normalized(self):
        suite = node("Test Suite", "iWatchUITests.SettingsTests",
                     node("Test Case", "testDark()", result="Passed"))
        paths = guard.executed_paths(report(node("UI test bundle", "iWatchUITests", suite)))
        self.assertEqual(guard.missing_selectors(paths, ["iWatchUITests/SettingsTests/testDark"]), [])


if __name__ == "__main__":
    unittest.main()
