"""Geometry and scene-completeness gate for private iWatch native capture sets.

Caller supplies observed orientation and posture from the test evidence; this
does not authenticate the run or replace reviewing the actual shot content.
"""
from pathlib import Path
import struct

SCENES = ("shows", "episode-progress", "movie-watchlist", "search", "movie-details")
PROFILES = {
    "iphone": (1206, 2622, "portrait", None),
    "duo-outer": (1398, 2034, "portrait", "folded"),
    "duo-inner": (2853, 2007, "landscape", "unfolded"),
    "ipad": (2752, 2064, "landscape", None),
}
PNG_HEADER = bytes.fromhex("89504e470d0a1a0a0000000d49484452")


def expected_paths(profile):
    if profile not in PROFILES:
        raise ValueError("Unknown iWatch capture profile")
    themes = ("dark", "light") if profile == "iphone" else ("dark",)
    return [f"{theme}/{scene}.png" for theme in themes for scene in SCENES]


def validate_set(root, profile, orientation, posture):
    root = Path(root)
    expected = expected_paths(profile)
    width, height, expected_orientation, expected_posture = PROFILES[profile]
    if (orientation, posture) != (expected_orientation, expected_posture):
        raise ValueError(f"Unexpected observed orientation or posture for {profile}")
    if not root.is_dir() or root.is_symlink():
        raise ValueError("Expected a private capture directory")
    actual = set()
    for theme in ("dark", "light"):
        folder = root / theme
        if folder.is_symlink():
            raise ValueError(f"Capture directory must not be a symlink: {theme}")
        if folder.exists():
            if not folder.is_dir():
                raise ValueError(f"Invalid capture directory: {theme}")
            actual.update(f"{theme}/{path.name}" for path in folder.iterdir())
    if actual != set(expected):
        raise ValueError(f"Capture inventory differs for {profile}")
    for relative in expected:
        path = root / relative
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Not a regular native capture: {relative}")
        with path.open("rb") as stream:
            header = stream.read(24)
        if len(header) != 24 or header[:16] != PNG_HEADER or struct.unpack(">II", header[16:]) != (width, height):
            raise ValueError(f"Incorrect PNG header or native geometry: {relative}")
    return expected
