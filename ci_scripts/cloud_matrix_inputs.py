"""Approve a bounded short-lived exact R2 fixture, never log the bearer URL."""
from datetime import datetime, timezone
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sys
import tarfile
import tempfile
from urllib.parse import parse_qs, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts" / "marketing"))
from marketing_r2 import get_fixture
from private_matrix_inputs import MAX_FILES, MAX_FILE_BYTES, MAX_TOTAL_BYTES, checked_name, stage

MAX_COMPRESSED = 48_000_000
LOCK = "private-matrix-input-lock.json"
BASE = "MarketingCaptureMatrixArt/"
REQUIRED_PARAMS = {"X-Amz-Algorithm", "X-Amz-Credential", "X-Amz-Date", "X-Amz-Expires",
                   "X-Amz-SignedHeaders", "X-Amz-Signature"}
OPTIONAL_PARAMS = {"X-Amz-Security-Token", "X-Amz-Content-Sha256"}


def authorize_get(url, now=None):
    u = urlsplit(url)
    variables = parse_qs(u.query, strict_parsing=True, keep_blank_values=True)
    if (u.scheme != "https" or not re.fullmatch(r"[0-9a-f]{32}\.r2\.cloudflarestorage\.com", u.netloc)
            or not re.fullmatch(r"/[a-z0-9][a-z0-9-]{2,62}/iwatch-matrix/[a-zA-Z0-9_-]+\.tgz", u.path)
            or u.fragment or not REQUIRED_PARAMS <= set(variables) <= REQUIRED_PARAMS | OPTIONAL_PARAMS
            or any(len(v) != 1 for v in variables.values())):
        raise ValueError("Expected a private signed R2 fixture object")
    values = {key: item[0] for key, item in variables.items()}
    if (values["X-Amz-Algorithm"] != "AWS4-HMAC-SHA256" or values["X-Amz-SignedHeaders"] != "host"
            or not values["X-Amz-Credential"].endswith("/auto/s3/aws4_request")
            or values.get("X-Amz-Content-Sha256", "UNSIGNED-PAYLOAD") != "UNSIGNED-PAYLOAD"
            or not re.fullmatch(r"[0-9a-f]{64}", values["X-Amz-Signature"])
            or not re.fullmatch(r"[0-9]{1,4}", values["X-Amz-Expires"])):
        raise ValueError("Unexpected exact signed GET parameters")
    created = datetime.strptime(values["X-Amz-Date"], "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc)
    lifetime = int(values["X-Amz-Expires"])
    age = ((now or datetime.now(timezone.utc)) - created).total_seconds()
    if not 30 <= lifetime <= 3600 or not -60 <= age < lifetime - 10:
        raise ValueError("Signed fixture URL is expired or not short-lived")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ValueError("Redirecting fixture URLs are not accepted")


def validate_archive(stream, folder):
    files = folder / "input"
    files.mkdir()
    total, lock, seen = 0, None, set()
    with tarfile.open(fileobj=stream, mode="r|gz") as archive:
        for member in archive:
            if (len(seen) >= MAX_FILES + 1 or member.name in seen or not member.isfile()
                    or not 0 < member.size <= MAX_FILE_BYTES):
                raise ValueError("Unsafe private fixture archive entry")
            seen.add(member.name)
            total += member.size
            if total > MAX_TOTAL_BYTES:
                raise ValueError("Private fixture expanding past limit")
            if member.name == LOCK:
                lock = json.load(archive.extractfile(member))
            elif member.name.startswith(BASE):
                filename = checked_name(member.name.removeprefix(BASE))
                with (files / filename).open("xb") as output:
                    output.write(archive.extractfile(member).read(member.size + 1))
            else:
                raise ValueError("Unexpected private fixture archive path")
    if not isinstance(lock, dict):
        raise ValueError("Missing approved fixture file lock")
    return files, lock


def stage_download(response, sha, dest):
    blob = response.read(MAX_COMPRESSED + 1)
    if len(blob) > MAX_COMPRESSED or hashlib.sha256(blob).hexdigest() != sha:
        raise ValueError("Private fixture archive digest or compressed size mismatch")
    with tempfile.TemporaryDirectory(prefix="iwatch-cloud-matrix-") as tmp:
        files, lock = validate_archive(io.BytesIO(blob), Path(tmp))
        stage(files, dest, lock)


def main():
    url = os.environ.pop("IWATCH_FIXTURE_URL", "")
    sha = os.environ.get("IWATCH_FIXTURE_SHA256", "")
    if not re.fullmatch(r"[0-9a-f]{64}", sha):
        raise ValueError("Expected a pinned private fixture archive digest")
    dest = Path(__file__).resolve().parents[1] / "iWatch" / "MarketingCaptureMatrixArt"
    if url:  # Retain the old explicit, short-lived test path.
        authorize_get(url)
        opener = build_opener(NoRedirect)
        with opener.open(Request(url, method="GET"), timeout=45) as response:
            stage_download(response, sha, dest)
    else:
        stage_download(io.BytesIO(get_fixture("iwatch",sha,MAX_COMPRESSED)),sha,dest)
    print("Staged the exact checksum-verified private iWatch fixture.")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # HTTP failures may embed the signed URL; do not print the exception.
        sys.exit("Private iWatch fixture staging failed; check scoped fixture access, digest, and archive format.")
