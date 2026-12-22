"""Verify and export an authorized private iWatch five-scene iPad XCTest result."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
from urllib.parse import urlsplit

from capture_matrix import SCENES, validate_set
from public_movie_result import DEVICE, require

CASE = "MarketingCaptureUITests/testCaptureFullIPadSet()"
PREFIX = "iwatch-marketing-dark-"


def select(summary, manifest):
    require(summary.get("result") == "Passed" and summary.get("passedTests") == 1
            and summary.get("failedTests") == 0 and summary.get("skippedTests") == 0,
            "Expected one successful private matrix test")
    configurations = summary.get("devicesAndConfigurations", [])
    require(len(configurations) == 1, "Require exactly one known destination")
    device = configurations[0]["device"]
    require(bool(device.get("deviceId")) and
            (device.get("modelName"), device.get("architecture"), device.get("platform"),
             device.get("osVersion"), device.get("osBuildNumber"))
            == (DEVICE, "arm64", "iOS Simulator", "27.3", "24C64"),
            "Expected the verified iPad M5 runtime")
    rows = [row for row in manifest if row.get("testIdentifier") == CASE]
    require(len(rows) == 1, "Missing the exact private iPad XCTest case")
    files = {}
    for item in rows[0]["attachments"]:
        visible = item.get("suggestedHumanReadableName", "")
        if not visible.startswith(PREFIX):
            continue
        key = visible.removeprefix(PREFIX).removesuffix(".png").split("_", 1)[0]
        require(visible.endswith(".png") and key in SCENES and key not in files,
                "Unexpected or duplicate marketing capture attachment")
        require(item.get("deviceId") == device["deviceId"] and item.get("isAssociatedWithFailure") is False,
                "Attachment from wrong or failed device")
        name = item.get("exportedFileName", "")
        require(re.fullmatch(r"[A-Za-z0-9._-]+\.png", name) and name not in files.values(),
                "Unsafe or duplicate attachment path")
        files[key] = name
    require(set(files) == set(SCENES), "Incomplete five-scene capture")
    return {key: files[key] for key in SCENES}, device


def export(result, output, sha, origin):
    require(re.fullmatch(r"[0-9a-f]{40}", sha), "Exact source SHA required")
    require(result.is_dir() and result.suffix == ".xcresult", "Expected private unpacked XCResult")
    require(not output.exists() and not output.is_symlink(), "Use a new private output directory")
    kind = origin.get("kind")
    require(kind in {"mac-native", "xcode-cloud-native"}, "Verified origin required")
    if kind == "xcode-cloud-native":
        address = urlsplit(origin.get("evidenceURL", ""))
        require(address.scheme == "https" and address.netloc == "appstoreconnect.apple.com" and
                "/builds/" in address.path and re.fullmatch(r"[1-9][0-9]*", str(origin.get("buildNumber", ""))),
                "Supply the previously verified App Store Connect build")
    def xc(*args):
        return subprocess.check_output(["xcrun", "xcresulttool", *args], text=True)
    summary = json.loads(xc("get", "test-results", "summary", "--path", str(result), "--format", "json"))
    with tempfile.TemporaryDirectory(prefix="iwatch-ipad-export-", dir=output.parent) as work:
        temporary = Path(work)
        attachments = temporary / "attachments"
        xc("export", "attachments", "--path", str(result), "--output-path", str(attachments))
        files, device = select(summary, json.loads((attachments / "manifest.json").read_text()))
        staging = temporary / "result"
        staging.mkdir(mode=0o700)
        (staging / "dark").mkdir()
        digests = {}
        for scene, name in files.items():
            source = attachments / name
            require(source.is_file() and not source.is_symlink(), "Expected a regular PNG attachment")
            data = source.read_bytes()
            relative = f"dark/{scene}.png"
            (staging / relative).write_bytes(data)
            digests[relative] = {"bytes":len(data), "sha256":hashlib.sha256(data).hexdigest()}
        validate_set(staging, "ipad", "landscape", None)
        manifest = {"schemaVersion":1,"app":"iWatch","source":{**origin,"testIdentifier":CASE},
                    "mode":"public-catalog-full-ipad","fixture":"approved-offline-catalog-severance",
                    "build":{"baseSHA":sha,"device":DEVICE,"orientation":"landscape","posture":None,
                             "profile":"ipad-13-m5-landscape","osVersion":"27.3","osBuild":device["osBuildNumber"]},
                    "width":2752,"height":2064,"sceneIDs":list(SCENES),"files":digests}
        (staging / "capture.json").write_text(json.dumps(manifest, indent=2)+"\n")
        staging.rename(output)

if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("result", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--base-sha", required=True)
    p.add_argument("--origin", required=True, type=Path)
    a=p.parse_args()
    export(a.result, a.output, a.base_sha, json.loads(a.origin.read_text()))
