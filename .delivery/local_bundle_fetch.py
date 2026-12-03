"""Compatibility entry point for the credential-free, explicit-SHA delivery CLI."""
from pathlib import Path
import runpy
import sys

script = Path(__file__).resolve().parents[1] / "scripts" / "ipa_delivery.py"
sys.path.insert(0, str(script.parent))
sys.argv = [str(script), "fetch", *sys.argv[1:]]
runpy.run_path(str(script), run_name="__main__")
