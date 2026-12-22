"""Seal only the reviewed real-title iPad scene from one validated private Apple XCResult."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import tempfile
from urllib.parse import urlsplit

PNG = b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR"
NAME = "iwatch-marketing-dark-movie-details-public"
TEST = "MarketingCaptureUITests/testCapturePublicMovieScene()"
DEVICE = "iPad Pro 13-inch (M5)"
SIZE = (2752, 2064)
FILE = "dark/movie-details.png"

def require(condition, detail):
    if not condition:
        raise ValueError(detail)

def png_size(data):
    require(len(data)>=24 and data[:16]==PNG,"Invalid screenshot PNG")
    return struct.unpack(">II",data[16:24])

def select(summary, manifest):
    require(summary.get("result")=="Passed" and summary.get("passedTests")==1 and summary.get("failedTests")==0
            and summary.get("skippedTests")==0,"Expected one successful capture test")
    devices=summary.get("devicesAndConfigurations",[])
    require(len(devices)==1,"Require a single-destination result")
    d=devices[0]["device"]
    require((d.get("modelName"),d.get("architecture"),d.get("platform"),d.get("osVersion"),d.get("osBuildNumber"))==
            (DEVICE,"arm64","iOS Simulator","27.3","24C64"),"Expected known Apple device and runtime")
    rows=[r for r in manifest if r.get("testIdentifier")==TEST]
    require(len(rows)==1,"Missing exact public movie test")
    nominal=lambda a:a.get("suggestedHumanReadableName","")
    files=[a for a in rows[0]["attachments"] if nominal(a)==NAME+".png" or
        (nominal(a).startswith(NAME+"_") and nominal(a).endswith(".png"))]
    require(len(files)==1,"Missing or duplicate expected movie attachment")
    item=files[0]
    require(item.get("deviceId")==d.get("deviceId") and item.get("isAssociatedWithFailure") is False,
            "Attachment from wrong or failed device")
    name=item.get("exportedFileName","")
    require(re.fullmatch(r"[A-Za-z0-9._-]+\.png",name),"Unsafe attachment path")
    return name,d

def output(result, root, sha, origin):
    require(re.fullmatch(r"[0-9a-f]{40}",sha),"Exact source SHA is required")
    require(result.is_dir() and result.name.endswith(".xcresult"),"Supply unpacked native XCTest results")
    route=origin["kind"]
    require(route in {"mac-native","xcode-cloud-native"},"Missing verified capture route")
    if route=="xcode-cloud-native":
        address=urlsplit(origin.get("evidenceURL",""))
        require(address.scheme=="https" and address.netloc=="appstoreconnect.apple.com" and "/builds/" in address.path and
                re.fullmatch(r"[1-9][0-9]*",str(origin.get("buildNumber",""))),"Provide the previously verified App Store Connect build")
    def xc(*args):return subprocess.check_output(["xcrun","xcresulttool",*args],text=True)
    summary=json.loads(xc("get","test-results","summary","--path",str(result),"--format","json"))
    with tempfile.TemporaryDirectory() as staging:
        directory=Path(staging)
        xc("export","attachments","--path",str(result),"--output-path",staging)
        file,d=select(summary,json.loads((directory/"manifest.json").read_text()))
        image=directory/file
        require(image.is_file() and not image.is_symlink(),"Screenshot must be a regular file")
        data=image.read_bytes()
        require(png_size(data)==SIZE,"Not the native geometry; do not stretch")
    root.mkdir(mode=0o700)
    image=root/FILE
    image.parent.mkdir()
    image.write_bytes(data)
    capture={"schemaVersion":1,"app":"iWatch","source":{**origin,"testIdentifier":TEST},
            "mode":"public-catalog-single-scene","fixture":"blade-runner-2049-demo-watchlist-reviewed-art",
            "build":{"baseSHA":sha,"device":DEVICE,"orientation":"landscape","posture":None,
                     "profile":"ipad-13-m5-landscape","osVersion":"27.3","osBuild":d["osBuildNumber"]},
            "width":SIZE[0],"height":SIZE[1],"sceneIDs":["movie-details"],
            "files":{FILE:{"bytes":len(data),"sha256":hashlib.sha256(data).hexdigest()}}}
    (root/"capture.json").write_text(json.dumps(capture,indent=2)+"\n")

if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("xcresult",type=Path);p.add_argument("output",type=Path)
    p.add_argument("--base-sha",required=True);p.add_argument("--origin",type=Path,required=True)
    a=p.parse_args()
    output(a.xcresult,a.output,a.base_sha,json.loads(a.origin.read_text()))
