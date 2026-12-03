"""Fail before compilation if tracked inputs contain build credentials or mutable actions."""
from pathlib import Path
import re
import subprocess

from ipa_delivery import reject_credentials


def main() -> None:
    paths = subprocess.check_output(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], text=True).split("\0")
    for name in filter(None, paths):
        path = Path(name)
        if not path.is_file():
            continue
        if path.suffix in {".ipa", ".p12", ".pfx", ".pem", ".key"}:
            raise SystemExit(f"FAIL: private build material is tracked: {name}")
        if name.startswith(("Sources/", "Entitlements/")):
            reject_credentials(name, path.read_bytes())
        if name.startswith(".github/workflows/"):
            source = path.read_text(encoding="utf-8")
            for action in re.findall(r"uses:\s*([^\s#]+)", source):
                if not action.startswith("./") and not re.fullmatch(r"[^@]+@[0-9a-f]{40}", action):
                    raise SystemExit(f"FAIL: mutable action reference: {name}")
            if "CLOUDCODE_PROVIDER_BOOTSTRAP" in source or "CLOUDCODE_PRIVATE_ARTIFACT_PASSWORD" in source:
                raise SystemExit(f"FAIL: retired build credential input: {name}")
    print("PASS: tracked build inputs exclude provider credential files and mutable actions")


if __name__ == "__main__":
    main()
