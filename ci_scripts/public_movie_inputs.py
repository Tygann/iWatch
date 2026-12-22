"""Stage only approved/pinned public movie art in the ephemeral iWatch test workspace."""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

ASSETS = {
    "public-capture-br2049-poster.jpg": ("https://image.tmdb.org/t/p/w500/gajva2L0rPYkEWjzgFlBXCAVBE5.jpg","3fd88fb520e0662cf9e1090c0a13b6d0f2d5ef31a3aae7859f074020125c8b5d"),
    "public-capture-br2049-backdrop.jpg": ("https://image.tmdb.org/t/p/w1280/gNdLJU9TxrpGx4dkZidjys3fyy0.jpg","fc507ef93daf42a02a9ee42ced887decc9b9a4bdacc71f110c158789b9f8a1e9"),
}

def check_bytes(blob, sha):
    if not blob.startswith(b"\xff\xd8\xff") or not blob.endswith(b"\xff\xd9") or not 1024<len(blob)<2500000:
        raise ValueError("Not the expected public JPEG")
    if hashlib.sha256(blob).hexdigest()!=sha:
        raise ValueError("Public JPEG digest differs from the approved input")

def fit(folder):
    if not folder.is_dir() or folder.is_symlink():
        raise ValueError("Unexpected fixture resource directory")

def stage(target):
    fit(target)
    with tempfile.TemporaryDirectory() as root:
        files={}
        for name,(url,sha) in ASSETS.items():
            out=Path(root)/name
            subprocess.run(["/usr/bin/curl","--disable","--proto","=https","--fail","--silent","--show-error","--max-time","18","--max-filesize","2500000",url,"--output",str(out)],check=True)
            files[name]=out.read_bytes()
            check_bytes(files[name],sha)
        for name, blob in files.items():
            with tempfile.NamedTemporaryFile(dir=target,prefix=".probe-",delete=False) as tmp:
                tmp.write(blob)
                name_tmp=tmp.name
            os.replace(name_tmp,target/name)
    print("Verified and staged two approved public iWatch fixture art hashes")

if __name__=="__main__":
    stage(Path(__file__).resolve().parent.parent/"iWatch"/"MarketingCaptureArt")
