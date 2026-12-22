"""Verify and export an authorized private iWatch five-scene iPad XCTest result."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
from urllib.parse import urlsplit

from iwatch_capture_matrix import PROFILES, SCENES, expected_paths, validate_set
from iwatch_public_movie_result import DEVICE, require

CASE = "MarketingCaptureUITests/testCaptureFullIPadSet()"
CLOUD_CASE = "MarketingCaptureUITests/testCaptureFullCloudProfile()"
PREFIX = "iwatch-marketing-"
PROFILE_RESULTS = {
    "ipad": (CASE, DEVICE, "ipad-13-m5-landscape"),
    "iphone": ("MarketingCaptureUITests/testCaptureFullPhoneSet()", "iPhone 18 Pro", "iphone-18-pro"),
    "duo-outer": ("MarketingCaptureUITests/testCaptureFullDuoFoldedSet()", "iPhone Duo", "duo-outer"),
    "duo-inner": ("MarketingCaptureUITests/testCaptureFullDuoUnfoldedSet()", "iPhone Duo", "duo-inner-landscape"),
}


def select(summary, manifest):
    files, device = select_profile(summary, manifest, "ipad")
    return {Path(key).stem: name for key, name in files.items()}, device

def mac_duo_model(summary, inventory):
    configurations = summary.get("devicesAndConfigurations", [])
    require(len(configurations) == 1, "Expected one local Duo simulator")
    uuid = configurations[0]["device"].get("deviceId")
    candidates = inventory.get("devices", {}).get("com.apple.CoreSimulator.SimRuntime.iOS-27-3", [])
    matches = [device for device in candidates if uuid and device.get("udid") == uuid]
    require(len(matches) == 1 and matches[0].get("deviceTypeIdentifier") ==
            "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo",
            "Generic local XCResult label is not backed by the exact Duo simulator UUID")
    return "iPhone Duo"

def cloud_destination(summary, manifest, attachments, profile, sha, build_number):
    configurations = summary.get("devicesAndConfigurations", [])
    require(len(configurations) == 1, "Expected one exact Apple Cloud destination")
    device = configurations[0]["device"]
    rows = [row for row in manifest if row.get("testIdentifier") == CLOUD_CASE]
    require(len(rows) == 1, "Missing dedicated Apple Cloud matrix test")
    items = [item for item in rows[0]["attachments"]
             if re.fullmatch(r"iwatch-matrix-apple-destination(?:_[A-Za-z0-9._-]+)?\.json",
                             item.get("suggestedHumanReadableName", ""))]
    require(len(items) == 1, "Missing unique Apple Cloud device attestation")
    item = items[0]
    require(item.get("deviceId") == device.get("deviceId") and item.get("isAssociatedWithFailure") is False,
            "Apple Cloud destination attestation belongs to a different device or failed test")
    name = item.get("exportedFileName", "")
    require(re.fullmatch(r"[A-Za-z0-9._-]+\.json", name), "Unsafe attestation filename")
    path = attachments/name
    require(path.is_file() and not path.is_symlink() and path.stat().st_size < 4096, "Invalid device attestation")
    evidence = json.loads(path.read_text())
    uuid = str(evidence.get("destinationUUID", ""))
    model = PROFILE_RESULTS[profile][1]
    expected_models = {model}
    if profile == "ipad":
        expected_models.update({f"{model} (12GB)", f"{model} (16GB)"})
    require(re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", uuid)
            and uuid.lower() == str(device.get("deviceId", "")).lower()
            and evidence.get("profile") == profile and evidence.get("destinationModel") in expected_models
            and evidence.get("runtime") == "iOS 27.3" and evidence.get("commit") == sha
            and evidence.get("buildNumber") == str(build_number),
            "Apple Cloud test metadata does not match the verified build, profile, device and runtime")
    return model


def select_profile(summary, manifest, profile, mac_verified_model=None, cloud_model=None):
    require(profile in PROFILE_RESULTS, "Unknown capture result profile")
    case, model, _ = PROFILE_RESULTS[profile]
    if cloud_model is not None:
        require(cloud_model == model, "Apple destination metadata does not match the profile")
        case = CLOUD_CASE
    expected = expected_paths(profile)
    require(summary.get("result") == "Passed" and summary.get("passedTests") == 1
            and summary.get("failedTests") == 0 and summary.get("skippedTests") == 0,
            "Expected one successful private matrix test")
    configurations = summary.get("devicesAndConfigurations", [])
    require(len(configurations) == 1, "Require exactly one known destination")
    device = configurations[0]["device"]
    reported = device.get("modelName")
    if reported == "iPhone" and profile.startswith("duo-") and (mac_verified_model == model or cloud_model == model):
        reported = model
    require(bool(device.get("deviceId")) and
            (reported, device.get("architecture"), device.get("platform"),
             device.get("osVersion"), device.get("osBuildNumber"))
            == (model, "arm64", "iOS Simulator", "27.3", "24C64"),
            "Expected the exact capture model and runtime")
    rows = [row for row in manifest if row.get("testIdentifier") == case]
    require(len(rows) == 1, "Missing the exact private XCTest case for this profile")
    files = {}
    for item in rows[0]["attachments"]:
        visible = item.get("suggestedHumanReadableName", "")
        if not visible.startswith(PREFIX):
            continue
        match = re.fullmatch(r"iwatch-marketing-(dark|light)-([a-z-]+)(?:_[A-Za-z0-9._-]+)?\.png", visible)
        require(bool(match), "Unexpected marketing capture attachment name")
        key = f"{match[1]}/{match[2]}.png"
        require(key in expected and key not in files, "Unexpected or duplicate marketing capture attachment")
        require(item.get("deviceId") == device["deviceId"] and item.get("isAssociatedWithFailure") is False,
                "Attachment from wrong or failed device")
        name = item.get("exportedFileName", "")
        require(re.fullmatch(r"[A-Za-z0-9._-]+\.png", name) and name not in files.values(),
                "Unsafe or duplicate attachment path")
        files[key] = name
    require(set(files) == set(expected), "Incomplete five-scene capture")
    return {key: files[key] for key in expected}, device


def export(result, output, sha, origin, profile="ipad"):
    require(profile in PROFILE_RESULTS, "Unknown capture result profile")
    case, model, provenance_profile = PROFILE_RESULTS[profile]
    width, height, orientation, posture = PROFILES[profile]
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
    mac_verified_model = None
    configurations = summary.get("devicesAndConfigurations", [])
    if (kind == "mac-native" and profile.startswith("duo-") and len(configurations) == 1
            and configurations[0]["device"].get("modelName") == "iPhone"):
        inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "--json"], text=True))
        mac_verified_model = mac_duo_model(summary, inventory)
    with tempfile.TemporaryDirectory(prefix="iwatch-ipad-export-", dir=output.parent) as work:
        temporary = Path(work)
        attachments = temporary / "attachments"
        xc("export", "attachments", "--path", str(result), "--output-path", str(attachments))
        evidence = json.loads((attachments / "manifest.json").read_text())
        cloud_model = None
        if kind == "xcode-cloud-native":
            cloud_model = cloud_destination(summary, evidence, attachments, profile, sha, origin["buildNumber"])
            case = CLOUD_CASE
        files, device = select_profile(summary, evidence, profile, mac_verified_model, cloud_model)
        staging = temporary / "result"
        staging.mkdir(mode=0o700)
        digests = {}
        for relative, name in files.items():
            source = attachments / name
            require(source.is_file() and not source.is_symlink(), "Expected a regular PNG attachment")
            data = source.read_bytes()
            (staging / relative).parent.mkdir(exist_ok=True)
            (staging / relative).write_bytes(data)
            digests[relative] = {"bytes":len(data), "sha256":hashlib.sha256(data).hexdigest()}
        validate_set(staging, profile, orientation, posture)
        manifest = {"schemaVersion":1,"app":"iWatch","source":{**origin,"testIdentifier":case},
                    "mode":f"public-catalog-full-{profile}","fixture":"approved-offline-catalog-severance",
                    "build":{"baseSHA":sha,"device":model,"orientation":orientation,"posture":posture,
                             "profile":provenance_profile,"osVersion":"27.3","osBuild":device["osBuildNumber"],
                             "deviceEvidence":("apple-test-destination-attestation" if cloud_model else
                                               "local-simulator-inventory-uuid" if mac_verified_model else "xcresult-model")},
                    "width":width,"height":height,"sceneIDs":list(SCENES),"files":digests}
        (staging / "capture.json").write_text(json.dumps(manifest, indent=2)+"\n")
        staging.rename(output)

if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("result", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--base-sha", required=True)
    p.add_argument("--origin", required=True, type=Path)
    p.add_argument("--profile", choices=tuple(PROFILE_RESULTS), default="ipad")
    a=p.parse_args()
    export(a.result, a.output, a.base_sha, json.loads(a.origin.read_text()), a.profile)
