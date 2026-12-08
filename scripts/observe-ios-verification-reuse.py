"""Verify same-tree, same-scope PR evidence for a protected main squash."""

from datetime import datetime, timedelta
import hashlib
import json
import os
import re
import subprocess
import urllib.request

WORKFLOW = ".github/workflows/ios.yml"
REQUIRED = "iWatch required verification"
PROOF_JOB = "iWatch PR simulator evidence"
ACTIONS_APP_ID = 15368
VERIFIED = "candidate-match"
NO_CHANGE = (
    WORKFLOW,
    "scripts/select-ios-tests.py",
    "scripts/observe-ios-verification-reuse.py",
    "scripts/verify-xcresult-tests.py",
    "scripts/time-ios-stage.sh",
    "scripts/require-ios-verification.sh",
)
HEX = re.compile(r"[a-f0-9]{40}")


def git(*args):
    return subprocess.check_output(["git", *args], text=True, stderr=subprocess.DEVNULL).strip()


def scopes_hash(unit, ui):
    scopes = [sorted(set(unit.split())), sorted(set(ui.split()))]
    return hashlib.sha256(json.dumps(scopes, separators=(",", ":")).encode()).hexdigest()


def marker(number, head, base, tree, scope):
    return f"iWatch proof v1 {number} {head} {base} {tree} {scope}"


def proof(number, base, head, synthetic, unit, ui):
    if not number.isdecimal() or int(number) < 1:
        raise ValueError
    if not all(HEX.fullmatch(value) for value in (base, head, synthetic)):
        raise ValueError
    if git("rev-parse", "HEAD") != synthetic or git("show", "-s", "--format=%P", synthetic).split() != [base, head]:
        raise ValueError
    return marker(number, head, base, git("rev-parse", "HEAD^{tree}"), scopes_hash(unit, ui))


def same_repo(ref, repo):
    return (ref.get("repo") or {}).get("full_name") == repo


def evaluate(api, repo, before, landed, requested_tree, unit, ui, ref_protected):
    if not ref_protected:
        return "branch-not-protected"
    if not (HEX.fullmatch(before) and HEX.fullmatch(landed)):
        return "event-boundary-missing"
    if git("show", "-s", "--format=%P", landed) != before or git("rev-parse", "HEAD") != landed:
        return "not-an-exact-squash-boundary"
    if git("diff", "--name-only", before, landed, "--", *NO_CHANGE):
        return "verification-implementation-changed"

    branch = api("branches/main")
    protection = branch.get("protection") or {}
    checks = protection.get("required_status_checks") or {}
    if not (branch.get("protected") and protection.get("enabled") and
            checks.get("enforcement_level") == "everyone" and
            {"context": REQUIRED, "app_id": ACTIONS_APP_ID} in checks.get("checks", [])):
        return "required-github-check-not-proven"

    # Bound API work; missing candidates always fall back, never skip.
    associated = api(f"commits/{landed}/pulls?per_page=20")
    candidates = []
    for item in associated:
        if item.get("merge_commit_sha") != landed or not isinstance(item.get("number"), int):
            continue
        pr = api(f'pulls/{item["number"]}')
        head, base = pr.get("head") or {}, pr.get("base") or {}
        if (pr.get("merged") is True and pr.get("state") == "closed" and
                pr.get("merge_commit_sha") == landed and base.get("ref") == "main" and
                same_repo(base, repo) and same_repo(head, repo) and HEX.fullmatch(head.get("sha") or "")):
            candidates.append(pr)
    if len(candidates) != 1:
        return "no-unique-trusted-merged-pr"
    pr = candidates[0]
    workflow = api("actions/workflows/ios.yml")
    if workflow.get("path") != WORKFLOW or workflow.get("state") != "active" or not isinstance(workflow.get("id"), int):
        return "workflow-identity-not-proven"
    head = pr["head"]["sha"]
    runs = api(f'actions/workflows/{workflow["id"]}/runs?event=pull_request&head_sha={head}&status=success&per_page=12')
    expected = marker(pr["number"], head, before, requested_tree, scopes_hash(unit, ui))
    matches = set()
    for run in runs.get("workflow_runs", []):
        attempt = run.get("run_attempt")
        if not isinstance(run.get("id"), int) or run["id"] < 1 or attempt != 1:
            continue
        if not (run.get("event") == "pull_request" and run.get("status") == "completed" and
                run.get("conclusion") == "success" and run.get("workflow_id") == workflow["id"] and
                run.get("path") == WORKFLOW and run.get("head_sha") == head and
                (run.get("repository") or {}).get("full_name") == repo and
                (run.get("head_repository") or {}).get("full_name") == repo and
                all(p.get("number") == pr["number"] for p in run.get("pull_requests", []))):
            continue
        latest = api(f'actions/runs/{run["id"]}')
        if not (latest.get("id") == run["id"] and latest.get("run_attempt") == attempt and
                latest.get("status") == "completed" and latest.get("conclusion") == "success" and
                latest.get("workflow_id") == workflow["id"] and latest.get("head_sha") == head):
            continue
        jobs = api(f'actions/runs/{run["id"]}/attempts/{attempt}/jobs?per_page=30').get("jobs", [])
        expected_jobs = {"verify", REQUIRED, PROOF_JOB}
        matched = [j for j in jobs if j.get("name") in expected_jobs]
        if (len(matched) != len(expected_jobs) or set(j["name"] for j in matched) != expected_jobs or
                any(j.get("run_id") != run["id"] or j.get("status") != "completed" or
                    j.get("conclusion") != "success" for j in matched)):
            continue
        by_name = {job["name"]: job for job in matched}
        try:
            def timestamp(record, key):
                return datetime.fromisoformat(record[key])

            merged_at = timestamp(pr, "merged_at")
            verified_at = timestamp(by_name["verify"], "completed_at")
            proof_at = timestamp(by_name[PROOF_JOB], "completed_at")
            if not (timestamp(latest, "created_at") <= verified_at <= merged_at <=
                    verified_at + timedelta(days=2) and
                    verified_at <= proof_at <= min(timestamp(latest, "updated_at"), merged_at + timedelta(minutes=10))):
                continue
        except (KeyError, TypeError, ValueError):
            continue
        simulator_steps = by_name["verify"].get("steps", [])
        tree_steps = [s for s in simulator_steps if (s.get("name") or "").startswith("iWatch verify tree ")]
        verify_steps = {s.get("name"): s.get("conclusion") for s in simulator_steps}
        if (len(tree_steps) != 1 or tree_steps[0].get("name") != f"iWatch verify tree {requested_tree}" or
                tree_steps[0].get("conclusion") != "success" or
                verify_steps.get("Build for testing") != "success" or
                verify_steps.get("Boot simulator") != "success"):
            continue
        if ((unit and verify_steps.get("Unit tests") != "success") or
                (ui and verify_steps.get("UI tests") != "success")):
            continue
        proof_steps = [s for s in by_name[PROOF_JOB].get("steps", [])
                       if (s.get("name") or "").startswith("iWatch proof v1 ")]
        if len(proof_steps) == 1 and proof_steps[0].get("name") == expected and proof_steps[0].get("conclusion") == "success":
            matches.add(run["id"])
    if len(matches) == 1:
        return VERIFIED
    if len(matches) > 1:
        return "ambiguous-matching-runs"
    return "same-tree-and-scope-evidence-not-found"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def api_client(repo, token):
    opener = urllib.request.build_opener(NoRedirect())

    def read(path):
        request = urllib.request.Request(
            f"https://api.github.com/repos/{repo}/{path}",
            headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json"},
        )
        with opener.open(request, timeout=8) as response:
            return json.load(response)

    return read


def main():
    env = os.environ
    unit, ui = env.get("UNIT_SELECTION", ""), env.get("UI_SELECTION", "")
    if env.get("MODE") == "record":
        # On PRs, only hand back a fixed-format non-secret proof marker.
        value = proof(env["PR_NUMBER"], env["PR_BASE_SHA"], env["PR_HEAD_SHA"], env["GITHUB_SHA"], unit, ui)
        with open(env["GITHUB_OUTPUT"], "a") as output:
            output.write(f"marker={value}\n")
        return
    result = "evidence-read-inconclusive"
    try:
        repo = env["GITHUB_REPOSITORY"]
        if repo != "Tygann/iWatch":
            result = "not-production-repository"
        else:
            result = evaluate(
                api_client(repo, env["GH_TOKEN"]), repo, env["PUSH_BASE_SHA"],
                env["GITHUB_SHA"], git("rev-parse", "HEAD^{tree}"),
                unit, ui, env.get("REF_PROTECTED") == "true",
            )
    except Exception:
        # Missing, malformed, or unavailable evidence requires fresh tests.
        pass
    reuse = result == VERIFIED
    with open(env["GITHUB_STEP_SUMMARY"], "a") as summary:
        outcome = "Reusing verified PR simulator results." if reuse else "Running fresh simulator verification."
        summary.write(f"## Post-merge simulator verification\n\n{result}. {outcome}\n")
    print(result)
    if reuse:
        with open(env["GITHUB_OUTPUT"], "a") as output:
            output.write("reuse=true\n")


if __name__ == "__main__":
    main()
