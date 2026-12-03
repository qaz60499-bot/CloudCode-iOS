"""Credential-free IPA inspection, provenance manifest, and explicit-run download.

This tool never dispatches workflows, reads provider credentials, or creates keys.
macOS signature/entitlement checks are separate and run before artifact upload.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import re
import subprocess
import zipfile
from pathlib import Path, PurePosixPath

ARTIFACT = "CloudCode-iOS-TrollStore-PRIVILEGED-no-key"
KEY_PATTERN = re.compile(rb"\b(?:sk|rk)-[A-Za-z0-9_-]{20,}")
SCAN_CHUNK_BYTES = 1024 * 1024
MAX_METADATA_BYTES = 8 * 1024 * 1024


def reject_credential_path(name: str) -> None:
    lowered = name.lower()
    basename = PurePosixPath(lowered).name
    if any(part in lowered for part in ("provider-bootstrap", "provider-config", "generatedsecrets", "/secrets/")) or basename == ".env" or basename.startswith(".env.") or basename.endswith((".pem", ".p12", ".pfx", ".key")):
        raise ValueError(f"credential-bearing file is forbidden: {name}")


def reject_credentials(name: str, data: bytes) -> None:
    reject_credential_path(name)
    lowered = name.lower()
    if KEY_PATTERN.search(data):
        raise ValueError(f"API-key-shaped bytes are forbidden: {name}")
    if lowered.endswith((".json", ".plist")):
        try:
            payload = json.loads(data) if lowered.endswith(".json") else plistlib.loads(data)
        except (ValueError, UnicodeError, plistlib.InvalidFileException):
            return

        def visit(value: object) -> None:
            if isinstance(value, dict):
                for key, child in value.items():
                    normalized = re.sub(r"[^a-z]", "", str(key).lower())
                    if normalized in {"secret", "apikey", "accesstoken", "refreshtoken", "privatekey", "authorization"} and child:
                        raise ValueError(f"nonempty credential field is forbidden: {name}")
                    visit(child)
            elif isinstance(value, list):
                for child in value:
                    visit(child)

        visit(payload)


def inspect_entry(archive: zipfile.ZipFile, entry: zipfile.ZipInfo) -> None:
    """Inspect binary members in bounded chunks, including a key across a boundary."""
    reject_credential_path(entry.filename)
    structured = entry.filename.lower().endswith((".json", ".plist"))
    if structured and entry.file_size > MAX_METADATA_BYTES:
        raise ValueError("structured resource exceeds the bounded metadata size")
    metadata = bytearray()
    tail = b""
    total = 0
    with archive.open(entry) as stream:
        while block := stream.read(SCAN_CHUNK_BYTES):
            total += len(block)
            if total > 512 * 1024 * 1024 or (structured and total > MAX_METADATA_BYTES):
                raise ValueError("ZIP entry exceeds bounded inspection size")
            if KEY_PATTERN.search(tail + block):
                raise ValueError(f"API-key-shaped bytes are forbidden: {entry.filename}")
            tail = block[-128:]
            if structured:
                metadata.extend(block)
    if structured:
        reject_credentials(entry.filename, bytes(metadata))


def inspect_ipa(path: Path, *, source_sha: str | None = None, build: str | None = None) -> dict:
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        names = [entry.filename for entry in entries]
        if len(names) != len(set(names)):
            raise ValueError("duplicate ZIP entries")
        if sum(entry.file_size for entry in entries) > 512 * 1024 * 1024:
            raise ValueError("IPA exceeds the bounded inspection size")
        for entry in entries:
            parts = PurePosixPath(entry.filename).parts
            if entry.filename.startswith(("/", "\\")) or ".." in parts or "\\" in entry.filename or ":" in entry.filename:
                raise ValueError("unsafe ZIP entry path")
            if not entry.is_dir():
                inspect_entry(archive, entry)
        app = "Payload/CloudCode.app/"
        required = {app + name for name in ("Info.plist", "CloudCode", "CloudCodeRootHelper", "CloudCodeVisionHelper", "PlugIns/CloudCodeShareExtension.appex/Info.plist", "PlugIns/CloudCodeShareExtension.appex/CloudCodeShareExtension")}
        if not required.issubset(names):
            raise ValueError("IPA is missing an app, helper, or share-extension entry")
        info = plistlib.loads(archive.read(app + "Info.plist"))
        share = plistlib.loads(archive.read(app + "PlugIns/CloudCodeShareExtension.appex/Info.plist"))
        if info.get("CFBundleIdentifier") != "com.cloudcode.ios" or share.get("CFBundleIdentifier") != "com.cloudcode.ios.share":
            raise ValueError("unexpected bundle identity")
        if share.get("NSExtension", {}).get("NSExtensionPointIdentifier") != "com.apple.share-services":
            raise ValueError("unexpected extension identity")
        actual_build = str(info.get("CFBundleVersion", ""))
        if not actual_build.isdigit() or str(share.get("CFBundleVersion")) != actual_build:
            raise ValueError("app and extension build numbers differ")
        actual_sha = info.get("CloudCodeSourceCommit", "")
        if not re.fullmatch(r"[0-9a-f]{40}", actual_sha):
            raise ValueError("missing source commit in compiled app metadata")
        if source_sha is not None and actual_sha != source_sha:
            raise ValueError("source commit mismatch")
        if build is not None and actual_build != str(build):
            raise ValueError("build mismatch")
    with path.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {
        "schemaVersion": 1,
        "ipaName": path.name,
        "sourceSHA": actual_sha,
        "build": actual_build,
        "version": info.get("CFBundleShortVersionString"),
        "sha256": digest,
        "sizeBytes": path.stat().st_size,
        "providerCredentialsIncluded": False,
        "signingMode": "TrollStore-local-signing",
    }


def validate_bundle(directory: Path, source_sha: str, build: str, run_id: str) -> dict:
    manifests = list(directory.glob("*.manifest.json"))
    ipas = list(directory.glob("*.ipa"))
    if len(manifests) != 1 or len(ipas) != 1:
        raise ValueError("expected exactly one IPA and one provenance manifest")
    metadata = json.loads(manifests[0].read_text(encoding="utf-8"))
    actual = inspect_ipa(ipas[0], source_sha=source_sha, build=build)
    if any(metadata.get(key) != value for key, value in actual.items()):
        raise ValueError("IPA provenance or hash mismatch")
    if metadata.get("sourceRunID") != str(run_id):
        raise ValueError("source run mismatch")
    return actual | {"sourceRunID": str(run_id), "ipa": str(ipas[0].resolve())}


def gh_json(gh: str, repo: str, endpoint: str) -> dict:
    return json.loads(subprocess.check_output([gh, "api", f"repos/{repo}/{endpoint}"], text=True))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    inspect = sub.add_parser("inspect")
    inspect.add_argument("ipa", type=Path)
    manifest = sub.add_parser("manifest")
    manifest.add_argument("ipa", type=Path)
    manifest.add_argument("--source-sha", required=True)
    manifest.add_argument("--build", required=True)
    manifest.add_argument("--run-id", required=True)
    fetch = sub.add_parser("fetch")
    fetch.add_argument("--repo", default="qaz60499-bot/CloudCode-iOS")
    fetch.add_argument("--run-id", required=True)
    fetch.add_argument("--source-sha", required=True)
    fetch.add_argument("--build", required=True)
    fetch.add_argument("--output", required=True, type=Path)
    fetch.add_argument("--gh", default="gh")
    args = parser.parse_args()
    if args.command == "inspect":
        result = inspect_ipa(args.ipa)
    else:
        if not re.fullmatch(r"[0-9a-f]{40}", args.source_sha) or not args.build.isdigit() or not args.run_id.isdigit():
            parser.error("source SHA must be a full lowercase commit hash; build and run ID must be decimal")
        if args.command == "manifest":
            result = inspect_ipa(args.ipa, source_sha=args.source_sha, build=args.build) | {"sourceRunID": args.run_id}
            args.ipa.with_suffix(".manifest.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        else:
            run = gh_json(args.gh, args.repo, f"actions/runs/{args.run_id}")
            if run.get("status") != "completed" or run.get("conclusion") != "success" or run.get("head_sha") != args.source_sha or run.get("path") != ".github/workflows/ios-ci.yml":
                raise ValueError("source must be a successful iOS CI run for the explicitly requested SHA")
            if args.output.exists() and any(args.output.iterdir()):
                raise ValueError("output directory must be empty")
            args.output.mkdir(parents=True, exist_ok=True)
            subprocess.run([args.gh, "run", "download", args.run_id, "--repo", args.repo, "--name", ARTIFACT, "--dir", str(args.output)], check=True)
            result = validate_bundle(args.output, args.source_sha, args.build, args.run_id)
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
