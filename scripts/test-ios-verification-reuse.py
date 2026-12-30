"""Fixture-only regressions for simulator reuse (no network or app code)."""

import importlib.util
import os
import subprocess
import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("observer", Path(__file__).with_name("observe-ios-verification-reuse.py"))
observer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(observer)
REPO = "Tygann/iWatch"
BASE, HEAD, LANDED, TREE, SYNTHETIC = (letter * 40 for letter in "abcde")
UNIT = "iWatchTests/iWatchSuite"
UI = "iWatchUITests/iWatchUITests/testQuickWatchStandard"


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.branch = {"protected": True, "protection": {"enabled": True, "required_status_checks": {
            "enforcement_level": "everyone",
            "checks": [{"context": observer.REQUIRED, "app_id": observer.ACTIONS_APP_ID}],
        }}}
        self.pr = {"number": 27, "state": "closed", "merged": True, "merged_at": "2026-12-01T10:00:00Z",
                   "merge_commit_sha": LANDED,
                   "base": {"ref": "main", "repo": {"full_name": REPO}},
                   "head": {"sha": HEAD, "repo": {"full_name": REPO}}}
        self.run = {"id": 10, "run_attempt": 1, "workflow_id": 89, "path": observer.WORKFLOW,
                    "event": "pull_request", "status": "completed", "conclusion": "success", "head_sha": HEAD,
                    "repository": {"full_name": REPO}, "head_repository": {"full_name": REPO},
                    "pull_requests": [], "created_at": "2026-12-01T08:00:00Z",
                    "updated_at": "2026-12-01T09:05:00Z"}
        self.latest = self.run.copy()
        self.runs = [self.run]
        self.proof_step = observer.marker(27, HEAD, BASE, TREE, observer.scopes_hash(UNIT, UI))
        self.jobs = [
            {"name": name, "run_id": 10, "status": "completed", "conclusion": "success",
             "completed_at": "2026-12-01T09:00:00Z",
             "steps": [{"name": step, "conclusion": "success"} for step in steps]}
            for name, steps in (
                ("verify", [f"iWatch verify tree {TREE}", "Build for testing", "Boot simulator", "Unit tests", "UI tests"]),
                (observer.REQUIRED, []),
                (observer.PROOF_JOB, [self.proof_step]),
            )
        ]

    def api(self, path):
        return {
            "branches/main": self.branch,
            f"commits/{LANDED}/pulls?per_page=20": [self.pr],
            "pulls/27": self.pr,
            "actions/workflows/ios.yml": {"id": 89, "path": observer.WORKFLOW, "state": "active"},
            f"actions/workflows/89/runs?event=pull_request&head_sha={HEAD}&status=success&per_page=12":
                {"workflow_runs": self.runs},
            "actions/runs/10": self.latest,
            "actions/runs/11": self.latest | {"id": 11},
            "actions/runs/11/attempts/1/jobs?per_page=30": {"jobs": [j | {"run_id": 11} for j in self.jobs]},
            "actions/runs/10/attempts/1/jobs?per_page=30": {"jobs": self.jobs},
        }[path]

    def evaluate(self, *, ref_protected=True, parents=BASE, tree=TREE, unit=UNIT, ui=UI, diff=""):
        with patch.object(observer, "git", side_effect=[parents, LANDED, diff]):
            return observer.evaluate(self.api, REPO, BASE, LANDED, tree, unit, ui, ref_protected)

    def test_exact_tree_required(self):
        self.assertEqual(self.evaluate(), observer.VERIFIED)
        self.assertNotEqual(self.evaluate(tree="f" * 40), observer.VERIFIED)

    def test_wrong_selectors_refused(self):
        self.assertNotEqual(self.evaluate(ui="iWatchUITests"), observer.VERIFIED)

    def test_unprotected_or_wrong_required_app_refused(self):
        self.assertEqual(self.evaluate(ref_protected=False), "branch-not-protected")
        self.branch["protection"]["required_status_checks"]["checks"][0]["app_id"] = -1
        self.assertEqual(self.evaluate(), "required-github-check-not-proven")

    def test_merge_boundary_and_workflow_changes_refused(self):
        self.assertEqual(self.evaluate(parents=f"{BASE} {HEAD}"), "not-an-exact-squash-boundary")
        self.assertEqual(self.evaluate(diff=observer.WORKFLOW), "verification-implementation-changed")

    def test_foreign_workflow_fork_and_retry_refused(self):
        for field, wrong in (("workflow_id", 1), ("head_repository", {"full_name": "fork/iWatch"}), ("run_attempt", 2)):
            good = self.run[field]
            self.run[field] = wrong
            self.assertNotEqual(self.evaluate(), observer.VERIFIED)
            self.run[field] = good

    def test_skipped_verify_step_or_missing_evidence_refused(self):
        self.jobs[0]["steps"][-1]["conclusion"] = "skipped"
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)
        self.jobs[0]["steps"][-1]["conclusion"] = "success"
        self.jobs[-1]["steps"] = []
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)

    def test_step_after_merge_is_not_prior_proof(self):
        self.jobs[0]["completed_at"] = "2026-12-01T11:00:00Z"
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)

    def test_stale_or_ambiguous_proof_refused(self):
        self.jobs[0]["completed_at"] = "2026-11-25T09:00:00Z"
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)
        self.jobs[0]["completed_at"] = "2026-12-01T09:00:00Z"
        self.jobs[-1]["steps"].append({"name": self.proof_step, "conclusion": "success"})
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)

    def test_wrong_pr_base_or_forged_marker_refused(self):
        self.jobs[-1]["steps"][0]["name"] = observer.marker(27, HEAD, "f" * 40, TREE, observer.scopes_hash(UNIT, UI))
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)
        self.jobs[-1]["steps"][0]["name"] = self.proof_step + " suffix"
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)

    def test_multiple_valid_run_ids_are_ambiguous(self):
        self.runs.append(self.run | {"id": 11})
        self.assertEqual(self.evaluate(), "ambiguous-matching-runs")

    def test_rerun_started_after_search_is_refused(self):
        self.latest["run_attempt"] = 2
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)

    def test_duplicate_verify_marker_or_stale_proof_is_refused(self):
        self.jobs[0]["steps"].append(self.jobs[0]["steps"][0].copy())
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)
        self.jobs[0]["steps"].pop()
        self.jobs[-1]["completed_at"] = "2026-12-01T13:00:00Z"
        self.assertNotEqual(self.evaluate(), observer.VERIFIED)

    def test_record_binds_actual_checkout_and_both_parents(self):
        with patch.object(observer, "git", side_effect=[SYNTHETIC, f"{BASE} {HEAD}", TREE]):
            self.assertEqual(observer.proof("27", BASE, HEAD, SYNTHETIC, UNIT, UI), self.proof_step)
        with patch.object(observer, "git", side_effect=[HEAD]):
            with self.assertRaises(ValueError):
                observer.proof("27", BASE, HEAD, SYNTHETIC, UNIT, UI)


class WorkflowGateTests(unittest.TestCase):
    def test_native_budget_leaves_headroom_for_the_complete_full_suite(self):
        workflow = Path(__file__).resolve().parent.parent / ".github/workflows/ios.yml"
        verify = workflow.read_text().split("\n  verify:\n", 1)[1].split("\n  required-verification:", 1)[0]
        # The latest full job reached 80m13s before cancellation, with
        # UI verification still running. Reserve at least 24 minutes
        # beyond the measured cutoff without removing any selectors.
        measured_total_seconds = 80 * 60 + 13
        minimum_headroom_seconds = 24 * 60
        timeout = int(next(line.split(":", 1)[1] for line in verify.splitlines()
                           if line.startswith("    timeout-minutes: ")))
        self.assertGreaterEqual(timeout * 60, measured_total_seconds + minimum_headroom_seconds)
        self.assertLessEqual(timeout, 110, "Keep the macOS job's maximum run time finite and bounded")
        self.assertIn("        timeout-minutes: 8", verify)  # Simulator boot remains separately bounded.

    def test_only_a_protected_main_push_can_use_proof(self):
        good = dict(PREFLIGHT_RESULT="success", SIMULATOR_REQUIRED="true",
                    SIMULATOR_RESULT="skipped", EVENT_NAME="push", REF_NAME="refs/heads/main",
                    REF_PROTECTED="true", RUN_ATTEMPT="1", REUSE_RESULT="success", REUSE_PROVEN="true")
        gate = Path(__file__).with_name("require-ios-verification.sh")
        cases = [
            ({}, True),
            ({"SIMULATOR_RESULT": "success", "REUSE_RESULT": "failure", "REUSE_PROVEN": ""}, True),
            ({"SIMULATOR_REQUIRED": "false", "REUSE_PROVEN": ""}, True),
            ({"SIMULATOR_RESULT": "failure"}, False),
            ({"SIMULATOR_RESULT": "cancelled"}, False),
            ({"SIMULATOR_RESULT": "timed_out"}, False),
            ({"EVENT_NAME": "pull_request"}, False),
            ({"EVENT_NAME": "workflow_dispatch"}, False),
            ({"EVENT_NAME": "schedule"}, False),
            ({"REF_NAME": "refs/heads/another"}, False),
            ({"REF_PROTECTED": "false"}, False),
            ({"RUN_ATTEMPT": "2"}, False),
            ({"PREFLIGHT_RESULT": "failure"}, False),
            ({"REUSE_RESULT": "skipped"}, False),
            ({"REUSE_RESULT": "failure"}, False),
            ({"REUSE_PROVEN": ""}, False),
            ({"REUSE_PROVEN": "True"}, False),
        ]
        for overrides, expected in cases:
            with self.subTest(overrides=overrides):
                result = subprocess.run(["bash", str(gate)], env=os.environ | good | overrides,
                                        capture_output=True, check=False)
                self.assertEqual(result.returncode == 0, expected, result.stderr)

    def test_api_failure_cannot_emit_a_positive_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "output"
            summary = Path(tmp) / "summary"
            env = dict(GITHUB_REPOSITORY=REPO, GH_TOKEN="fixture", PUSH_BASE_SHA=BASE,
                       GITHUB_SHA=LANDED, REF_PROTECTED="true", GITHUB_OUTPUT=str(output),
                       GITHUB_STEP_SUMMARY=str(summary))
            with patch.dict(os.environ, env, clear=True), patch.object(observer, "git", return_value=TREE):
                with patch.object(observer, "api_client", side_effect=OSError):
                    observer.main()
                self.assertFalse(output.exists())
                with patch.object(observer, "evaluate", return_value=observer.VERIFIED):
                    observer.main()
                self.assertEqual(output.read_text(), "reuse=true\n")


if __name__ == "__main__":
    unittest.main()
