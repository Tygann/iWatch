#!/usr/bin/env python3
"""Reject tracked local iWatch configuration without logging matching content."""

import argparse
import subprocess
import sys


# Git's ERE and a separate exact-path check cover assignments and the local
# plist. They are guardrails, not a general-purpose secret scanner.
ASSIGNMENT = r'(TRAKT_CLIENT_SECRET|TMDB_API_KEY)["\x27]?[[:space:]]*[=:][[:space:]]*["\x27]?[A-Za-z0-9_-]{24,}'
MAX_NEW_COMMITS = 500


def git(*args):
    # Never forward Git output or its exception text to public CI logs.
    return subprocess.run(
        ["git", *args], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False
    )


def check_revision(revision):
    tree = git("ls-tree", "-r", "--name-only", "-z", revision, "--", "iWatch/Secrets.plist")
    if tree.returncode:
        raise RuntimeError
    if b"iWatch/Secrets.plist\0" in tree.stdout:
        return False
    match = git(
        "grep", "-I", "-q", "-E", "--no-textconv", ASSIGNMENT, revision,
        "--", ".", ":!iWatch/Secrets.example.plist",
    )
    if match.returncode not in (0, 1):
        raise RuntimeError
    return match.returncode == 1


def verify(base, head):
    if git("rev-parse", "--verify", f"{head}^{{commit}}").returncode:
        raise RuntimeError
    revisions = [head]
    if base:
        if git("rev-parse", "--verify", f"{base}^{{commit}}").returncode:
            raise RuntimeError
        result = git("rev-list", f"--max-count={MAX_NEW_COMMITS + 1}", head, f"^{base}", "--")
        if result.returncode:
            raise RuntimeError
        new_revisions = result.stdout.decode("ascii").splitlines()
        if len(new_revisions) > MAX_NEW_COMMITS:
            raise RuntimeError
        revisions.extend(new_revisions)
    return all(check_revision(revision) for revision in dict.fromkeys(revisions))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", help="Trusted event base; older history is not rescanned")
    parser.add_argument("--head", default="HEAD")
    args = parser.parse_args()
    try:
        passed = verify(args.base, args.head)
    except (RuntimeError, OSError, UnicodeError):
        print("Could not verify the committed configuration boundary.", file=sys.stderr)
        return 2
    if not passed:
        print("Blocked committed local configuration. Review the changed files privately.", file=sys.stderr)
        return 1
    print("Committed configuration guard passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
