"""Lock and stage authorized offline inputs in a separate capture checkout.

The source and manifest are private, approved files supplied by the caller.
This tool does not download, publish, or approve artwork or catalog data.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import tempfile

DESTINATION = "MarketingCaptureMatrixArt"
SEEDS = ("marketseed.json", "marketseed-severance.json")
SAFE = re.compile(r"(?:marketapi-[a-z0-9-]+\.json|[A-Za-z0-9]{10,44}\.(?:png|jpg))")
MAX_FILES = 1024
MAX_FILE_BYTES = 4_000_000
MAX_TOTAL_BYTES = 80_000_000


def checked_name(name):
    if name not in SEEDS and not SAFE.fullmatch(name):
        raise ValueError(f"Unexpected fixture entry: {name!r}")
    return name


def read_fixture(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_FILE_BYTES:
        raise ValueError(f"Invalid fixture file: {path.name}")
    data = path.read_bytes()
    if not 0 < len(data) <= MAX_FILE_BYTES:
        raise ValueError(f"Invalid fixture size: {path.name}")
    if path.suffix == ".json":
        parsed = json.loads(data)
        if not isinstance(parsed, dict):
            raise ValueError(f"Invalid fixture JSON: {path.name}")
        if path.name in SEEDS and not (
                isinstance(parsed.get("movies"), list) and isinstance(parsed.get("shows"), list)
                and isinstance(parsed.get("episodes"), dict)):
            raise ValueError(f"Invalid demo seed schema: {path.name}")
    elif path.suffix == ".png" and not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError(f"Expected a PNG: {path.name}")
    elif path.suffix == ".jpg" and not (data.startswith(b"\xff\xd8\xff") and data.endswith(b"\xff\xd9")):
        raise ValueError(f"Expected a JPEG: {path.name}")
    return data


def inventory(source):
    if source.is_symlink() or not source.is_dir():
        raise ValueError("Expected a regular directory of private iWatch fixture inputs")
    entries = sorted(source.iterdir())
    if len(entries) > MAX_FILES or not set(SEEDS).issubset(p.name for p in entries):
        raise ValueError("Unexpected matrix inventory or missing demo seed")
    files, total = {}, 0
    for path in entries:
        checked_name(path.name)
        data = read_fixture(path)
        total += len(data)
        if total > MAX_TOTAL_BYTES:
            raise ValueError("Fixture total exceeds expected private bundle size")
        files[path.name] = hashlib.sha256(data).hexdigest()
    return {"version": 1, "files": files}


def stage(source, destination, approved_manifest):
    if destination.name != DESTINATION or destination.parent.is_symlink() or not destination.parent.is_dir():
        raise ValueError("Unexpected fixture destination")
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(destination)
    if inventory(source) != approved_manifest:
        raise ValueError("Private fixture paths or digests differ from the approved manifest")
    with tempfile.TemporaryDirectory(prefix=".iwatch-matrix-", dir=destination.parent) as tmp:
        validated = Path(tmp)/DESTINATION
        validated.mkdir()
        for name in approved_manifest["files"]:
            # Verify the complete copied set too, including changes during transfer.
            shutil.copyfile(source / name, validated / name, follow_symlinks=False)
        if inventory(validated) != approved_manifest:
            raise ValueError("Private fixture changed while staging")
        validated.rename(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--stage-to", type=Path)
    args = parser.parse_args()
    if (args.manifest is None) != (args.stage_to is None):
        parser.error("--manifest and --stage-to must be supplied together")
    if args.manifest is None:
        print(json.dumps(inventory(args.source), indent=2))
    else:
        stage(args.source, args.stage_to, json.loads(args.manifest.read_text()))


if __name__ == "__main__":
    main()
