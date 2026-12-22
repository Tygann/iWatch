"""One-shot native screen capture, scoped to Apple's nominated test simulator."""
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
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
EXPECTED = (2752, 2064)
MAGIC = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR"
REQUEST = "iwatch-apple-landscape-probe.request"
RUNNER = "com.tyler.iWatchUITests.xctrunner"

def verify_device(inventory, udid):
    match = [row for row in inventory["devices"].get(RUNTIME, []) if row.get("udid") == udid]
    # Some Apple runner configurations select the exact 16 GB hardware variant.
    if len(match) != 1 or match[0].get("deviceTypeIdentifier") not in {
        MODEL, "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB"
    }:
        raise ValueError("Expected the exact iPad Pro 13-inch (M5) on iOS 27.3")

def verify_png(data):
    if len(data) < 24 or data[:16] != MAGIC or struct.unpack_from(">II",data,16) != EXPECTED:
        raise ValueError("Expected a native landscape 2752×2064 PNG")

def simctl(*args):
    return subprocess.check_output(["xcrun","simctl",*args],timeout=8,stderr=subprocess.DEVNULL)

def validated_request_count(option):
    if option is None:
        return REQUEST, 1
    if option == "--five-scenes":
        return "iwatch-apple-ipad-matrix.request", 5
    raise ValueError("Unknown exact iPad capture mode")

def run(udid, option=None):
    request_name, target_count = validated_request_count(option)
    completed = set()
    if not re.fullmatch(r"[A-Fa-f0-9-]{36}", udid):
        raise ValueError("No exact test destination UUID")
    verify_device(json.loads(simctl("list","devices","--json")),udid)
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
            simctl("io",udid,"screenshot","--type=png","--display=1","--mask=ignored",str(native))
            data=native.read_bytes()
        verify_png(data)
        target=container/"tmp"/("iwatch-landscape-"+nonce+".png")
        temp=target.with_suffix(".tmp")
        fd=os.open(temp,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        with os.fdopen(fd,"wb") as f: f.write(data)
        os.replace(temp,target)
        print("Verified iPad Pro 13-inch (M5) iOS 27.3 landscape 2752×2064 native display 1")
        completed.add(nonce)
        if len(completed) == target_count:
            return
    raise TimeoutError(f"Captured {len(completed)} of {target_count} native iPad screenshots")

if __name__=="__main__":
    run(*sys.argv[1:])
