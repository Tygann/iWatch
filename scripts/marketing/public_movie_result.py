"""Compatibility entrypoint for the app-owned capture exporter in ci_scripts."""
from pathlib import Path
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "ci_scripts"))
if __name__ == "__main__":
    import runpy
    runpy.run_module("iwatch_public_movie_result",run_name="__main__")
else:
    from iwatch_public_movie_result import *
