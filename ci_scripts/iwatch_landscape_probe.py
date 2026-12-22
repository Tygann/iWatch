"""One-shot native screen capture, scoped to Apple's nominated test simulator."""
from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import time

MODEL = "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB"
DUO_MODEL = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
EXPECTED = (2752, 2064)
MAGIC = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR"
REQUEST = "iwatch-apple-landscape-probe.request"
RUNNER = "com.tyler.iWatchUITests.xctrunner"

IPAD_MODELS = frozenset({MODEL, "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB"})

@dataclass(frozen=True)
class CaptureSpec:
    request: str
    requests: int
    model_types: frozenset
    display: int
    geometry: tuple

def capture_spec(option):
    if option is None:
        return CaptureSpec(REQUEST, 1, IPAD_MODELS, 1, EXPECTED)
    if option == "--five-scenes":
        return CaptureSpec("iwatch-apple-ipad-matrix.request", 5, IPAD_MODELS, 1, EXPECTED)
    if option == "--duo-unfolded":
        return CaptureSpec("iwatch-apple-duo-unfolded.request", 5, frozenset({DUO_MODEL}), 3, (2853, 2007))
    raise ValueError("Unknown exact native capture mode")

def verify_device(inventory, udid, model_types=IPAD_MODELS):
    match = [row for row in inventory["devices"].get(RUNTIME, []) if row.get("udid") == udid]
    if len(match) != 1 or match[0].get("deviceTypeIdentifier") not in model_types:
        raise ValueError("Unexpected exact capture device or iOS 27.3 runtime")

def verify_png(data, expected=EXPECTED):
    if len(data) < 24 or data[:16] != MAGIC or struct.unpack_from(">II",data,16) != expected:
        raise ValueError(f"Expected a native {expected[0]}×{expected[1]} PNG")

def simctl(*args):
    return subprocess.check_output(["xcrun","simctl",*args],timeout=8,stderr=subprocess.DEVNULL)

def validated_request_count(option):
    spec = capture_spec(option)
    return spec.request, spec.requests

def run(udid, option=None):
    spec = capture_spec(option)
    request_name, target_count = spec.request, spec.requests
    completed = set()
    if not re.fullmatch(r"[A-Fa-f0-9-]{36}", udid):
        raise ValueError("No exact test destination UUID")
    verify_device(json.loads(simctl("list","devices","--json")),udid,spec.model_types)
    deadline=time.monotonic()+(600 if target_count == 5 else 180)
    request = None
    while time.monotonic()<deadline:
        if request is None or not request.parent.is_dir():
            try:
                container=Path(simctl("get_app_container",udid,RUNNER,"data").decode().strip()).resolve()
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                # CoreSimulator can be temporarily busy installing the runner.
                time.sleep(.3)
                continue
            if udid.lower() not in [x.lower() for x in container.parts]:
                raise ValueError("Unexpected capture runner container")
            request=container/"tmp"/request_name
        try:
            nonce=request.read_text().strip()
        except FileNotFoundError:
            time.sleep(.2)
            continue
        if nonce in completed:
            time.sleep(.2)
            continue
        if not re.fullmatch(r"[A-F0-9-]{36}",nonce):
            raise ValueError("Invalid probe request")
        # simctl's screenshot output mode is a path on this Xcode, including "-".
        with tempfile.TemporaryDirectory(prefix="iwatch-apple-landscape-") as work:
            native=Path(work)/"native.png"
            simctl("io",udid,"screenshot","--type=png",f"--display={spec.display}","--mask=ignored",str(native))
            data=native.read_bytes()
        verify_png(data, spec.geometry)
        target=container/"tmp"/("iwatch-landscape-"+nonce+".png")
        temp=target.with_suffix(".tmp")
        fd=os.open(temp,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        with os.fdopen(fd,"wb") as f: f.write(data)
        os.replace(temp,target)
        print(f"Verified iOS 27.3 native display {spec.display}: {spec.geometry[0]}×{spec.geometry[1]}")
        completed.add(nonce)
        if len(completed) == target_count:
            return
    raise TimeoutError(f"Captured {len(completed)} of {target_count} native screenshots")

if __name__=="__main__":
    run(*sys.argv[1:])
