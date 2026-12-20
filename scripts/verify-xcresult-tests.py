#!/usr/bin/env python3
"""Require executed test cases for every xcodebuild -only-testing selector."""

import argparse
import json
from pathlib import Path
import subprocess
from urllib.parse import unquote, urlparse


# A skipped test or an empty passing suite is not execution evidence. A known
# failure still ran; xcodebuild remains responsible for the job's pass/fail.
EXECUTED = {"Passed", "Failed", "Expected Failure"}
BUNDLE = {"Unit test bundle", "UI test bundle"}


def components(identifier):
    return tuple(part.split("(", 1)[0].rsplit(".", 1)[-1]
                 for part in identifier.split("/") if part)


def executed_paths(report):
    paths = set()

    def visit(node, target=None, suites=()):
        kind = node["nodeType"]
        if kind in BUNDLE:
            target = node["name"].removesuffix(".xctest")
            suites = ()
        elif kind == "Test Suite":
            suites += components(node["name"])
        elif kind == "Test Case" and target and node.get("result") in EXECUTED:
            # The URL is qualified with the target when present. Use the
            # enclosing bundle and relative identifier for older results.
            url = node.get("nodeIdentifierURL")
            if url:
                qualified = components(unquote(urlparse(url).path))
                if len(qualified) >= 3:
                    # A conflicting target cannot be repaired by a relative ID.
                    if qualified[1] == target:
                        paths.add(qualified[1:])
                    return
            relative = components(node.get("nodeIdentifier", node["name"]))
            if relative and relative[0] == target:
                paths.add(relative)
            elif len(relative) > 1:
                paths.add((target, *relative))
            elif relative:
                paths.add((target, *suites, *relative))
            return

        for child in node.get("children", []):
            visit(child, target, suites)

    for root in report["testNodes"]:
        visit(root)
    return paths


def missing_selectors(paths, selectors):
    missing = []
    for selector in selectors:
        prefix = components(selector)
        if not prefix or not any(path[:len(prefix)] == prefix for path in paths):
            missing.append(selector)
    return missing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("selectors", nargs="+")
    args = parser.parse_args()
    try:
        result = subprocess.check_output(
            ["xcrun", "xcresulttool", "get", "test-results", "tests",
             "--path", str(args.bundle)], text=True)
        paths = executed_paths(json.loads(result))
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Could not read test results in {args.bundle}: {error}\n")
    missing = missing_selectors(paths, args.selectors)
    if missing:
        parser.exit(1, "No executed test cases for: " + ", ".join(missing) + "\n")
    print(f"Verified {len(args.selectors)} selected test scope(s) "
          f"against {len(paths)} distinct executed test case(s) in {args.bundle.name}.")


if __name__ == "__main__":
    main()
