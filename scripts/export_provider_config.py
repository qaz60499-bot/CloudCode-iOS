#!/usr/bin/env python3
"""Export selected runtime providers as a private, mobile-independent v2 import.

No output path means dry-run. An explicit output must be a new file in an
existing directory outside Git worktrees and the source runtime directory.
This command never contacts providers and never prints credentials or paths.
"""
from __future__ import annotations

import argparse
import hashlib
import ipaddress
import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

DEFAULT_RUNTIME = Path(r"D:\wendangcodex\CloudRuntime")
PROTOCOLS = frozenset(("openai_chat", "openai_responses", "anthropic"))
AUTH_MODES = frozenset(("bearer", "x-api-key", "both"))
ID_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,95}\Z")


class ExportError(Exception):
    """An intentionally non-secret diagnostic safe for console output."""


def fingerprint(secret: str) -> str:
    return hashlib.sha256(secret.encode("utf-8")).hexdigest()


def _text(value: object, limit: int = 512) -> str:
    if (not isinstance(value, str) or not value or value != value.strip()
            or len(value.encode("utf-8")) > limit or any(ord(c) < 32 or ord(c) == 127 for c in value)):
        raise ExportError("Provider metadata contains an invalid text field.")
    return value


def _items(value: object, *, protocols: bool = False) -> list[str]:
    if not isinstance(value, list) or not value or len(value) > (3 if protocols else 4096):
        raise ExportError("A nonempty model and protocol catalog is required for every exported key.")
    result = list(dict.fromkeys(_text(item) for item in value))
    if protocols and any(item not in PROTOCOLS for item in result):
        raise ExportError("Unsupported protocol; export supports openai_chat, openai_responses and anthropic only.")
    return result


def _auth(value: object) -> str:
    if not isinstance(value, str) or value not in AUTH_MODES:
        raise ExportError("An explicit supported authentication mode is required.")
    return value


def validate_base_url(value: object) -> str:
    url = _text(value, 4096)
    try:
        parsed = urlsplit(url)
        host = (parsed.hostname or "").lower().rstrip(".")
        if (parsed.scheme.lower() != "https" or not host or parsed.username is not None
                or parsed.password is not None or "?" in url or "#" in url
                or "\\" in url or "%" in parsed.netloc or any(c.isspace() for c in url)
                or parsed.port == 0):
            raise ValueError
        # Accessing port validates its syntax and range; no DNS/network request.
        parsed.port
        if host == "localhost" or host.endswith(".localhost") or host == "localhost.localdomain":
            raise ExportError("Loopback PC relay endpoints cannot be exported for independent mobile use.")
        if not host.isascii():
            raise ValueError
        try:
            address = ipaddress.ip_address(host)
        except ValueError:
            # Reject legacy numeric IP spellings accepted as loopback by clients.
            if (re.fullmatch(r"(?:0x[0-9a-f]+|[0-9]+)(?:\.(?:0x[0-9a-f]+|[0-9]+))*", host)
                    or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?", label)
                               for label in host.encode("idna").decode("ascii").split("."))):
                raise ValueError
        else:
            mapped = getattr(address, "ipv4_mapped", None)
            if address.is_loopback or address.is_unspecified or (mapped and (mapped.is_loopback or mapped.is_unspecified)):
                raise ExportError("Loopback PC relay endpoints cannot be exported for independent mobile use.")
    except (ValueError, UnicodeError):
        raise ExportError("Endpoint must be HTTPS without credentials, query, fragment or ambiguous host syntax.") from None
    return url.rstrip("/")


def _linked(path: Path) -> bool:
    return path.is_symlink() or (hasattr(path, "is_junction") and path.is_junction())


def _source_path(runtime: Path, path: Path) -> Path:
    if (not path.resolve().is_relative_to(runtime)
            or any(_linked(parent) for parent in (path, *path.parents) if parent != runtime and parent.is_relative_to(runtime))):
        raise ExportError("Source paths must stay inside the runtime without symbolic links or junctions.")
    return path


def _read_text(path: Path, limit: int) -> str:
    if path.stat().st_size > limit:
        raise ExportError("Source file exceeds the supported size limit.")
    return path.read_text(encoding="utf-8-sig")


def read_keys(runtime: Path, provider_id: str) -> list[str]:
    if not ID_PATTERN.fullmatch(provider_id):
        raise ExportError("Provider IDs may contain only letters, digits, hyphens and underscores.")
    stem = "tabitoken" if provider_id == "tabitoken" else "custom-" + provider_id
    keys: list[str] = []
    for suffix in (".key", "-extra.keys"):
        path = _source_path(runtime, runtime / ".secrets" / (stem + suffix))
        if not path.exists():
            continue
        for line in _read_text(path, 1024 * 1024).splitlines():
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            for part in line.split(","):
                secret = part.strip()
                if not secret:
                    continue
                _text(secret, 16384)
                if any(character.isspace() for character in secret):
                    raise ExportError("A local key contains whitespace and cannot be imported.")
                if secret not in keys:
                    keys.append(secret)
    if not keys:
        raise ExportError("A selected provider has no local keys.")
    return keys


def make_provider(row: dict, secrets: list[str]) -> dict:
    if not 1 <= len(secrets) <= 32:
        raise ExportError("A provider must contain between 1 and 32 keys.")
    provider_id = row["id"]
    label = _text(row.get("label"), 200)
    base_url = validate_base_url(row.get("base_url"))
    catalog = row.get("key_capabilities")
    if catalog is not None and not isinstance(catalog, dict):
        raise ExportError("The per-key capability catalog is malformed.")
    provider_auth = _auth(row.get("auth_mode"))
    keys: list[dict] = []
    auth_modes: set[str] = set()
    for index, secret in enumerate(secrets, 1):
        digest = fingerprint(secret)
        scope = catalog.get(digest) if catalog else row
        if not isinstance(scope, dict):
            raise ExportError("A selected key has no matching capability catalog; provider-wide fallback was refused.")
        if scope.get("stale") is not None and scope.get("stale") is not False:
            raise ExportError("A selected key has stale capabilities; refresh its catalog before export.")
        status = scope.get("status")
        if status is not None and status not in ("ok", "success", "verified", "ready", "available", "fresh"):
            raise ExportError("A selected key has an unverified capability status.")
        auth_modes.add(_auth(scope.get("auth_mode", provider_auth)))
        keys.append({"slotID": f"slot-{index}", "label": f"Key {index}",
                     "secret": secret, "fingerprint": digest,
                     "models": _items(scope.get("models")),
                     "protocols": _items(scope.get("protocols"), protocols=True)})
    if len(auth_modes) != 1:
        raise ExportError("Per-key authentication modes differ; this import format requires one unambiguous provider mode.")
    models = list(dict.fromkeys(model for key in keys for model in key["models"]))
    if len(models) > 4096:
        raise ExportError("The combined model catalog exceeds the mobile import limit.")
    protocols = list(dict.fromkeys(protocol for key in keys for protocol in key["protocols"]))
    preferred = row.get("preferred_protocol", protocols[0])
    if preferred not in protocols:
        raise ExportError("The preferred protocol is unavailable to the exported keys.")
    return {"providerID": "imported-" + provider_id, "displayName": label,
            "baseURL": base_url, "protocols": protocols, "preferredProtocol": preferred,
            "authMode": next(iter(auth_modes)), "models": models, "keys": keys}


def build_payload(runtime: Path, provider_ids: list[str]) -> dict:
    if not provider_ids:
        raise ExportError("Select at least one provider with --provider; exporting all providers is never implicit.")
    selected = list(dict.fromkeys(provider_ids))
    if len(selected) > 64:
        raise ExportError("At most 64 providers may be exported in one configuration.")
    if any(not ID_PATTERN.fullmatch(provider_id) for provider_id in selected):
        raise ExportError("Provider IDs may contain only letters, digits, hyphens and underscores.")
    runtime = runtime.resolve(strict=True)
    registry = _source_path(runtime, runtime / "custom_providers.json")
    data = json.loads(_read_text(registry, 16 * 1024 * 1024))
    if not isinstance(data, dict) or not isinstance(data.get("providers"), list):
        raise ExportError("The provider registry must contain a providers array.")
    providers = []
    for provider_id in selected:
        matches = [row for row in data["providers"] if isinstance(row, dict) and row.get("id") == provider_id]
        if len(matches) != 1:
            raise ExportError("A selected provider is missing metadata or has duplicate registry entries.")
        row = matches[0]
        if row.get("enabled") is not True:
            raise ExportError("A selected provider is not explicitly enabled.")
        providers.append(make_provider(row, read_keys(runtime, provider_id)))
    payload = {"schemaVersion": 2,
            "generatedAt": datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
            "providers": providers}
    serialized_payload(payload)
    return payload


def serialized_payload(payload: dict) -> str:
    text = json.dumps(payload, ensure_ascii=False, indent=2) + "\n"
    if len(text.encode("utf-8")) > 1_048_576:
        raise ExportError("Serialized configuration exceeds the 1 MB mobile import limit.")
    return text


def validate_output(output: Path, runtime: Path) -> Path:
    absolute = Path(os.path.abspath(output))
    if ":" in absolute.name or (hasattr(os.path, "isreserved") and os.path.isreserved(absolute)):
        raise ExportError("Output requires a regular filename without reserved names or alternate data streams.")
    if any(_linked(path) for path in (absolute, *absolute.parents)):
        raise ExportError("Output paths may not traverse symbolic links or junctions.")
    resolved = absolute.resolve()
    if resolved.is_relative_to(runtime.resolve()):
        raise ExportError("Output must be outside the source runtime directory and its secrets.")
    if any(os.path.lexists(parent / ".git") for parent in (resolved.parent, *resolved.parent.parents)):
        raise ExportError("Output must be outside every Git worktree, including ignored directories.")
    if os.path.lexists(resolved):
        raise ExportError("Output already exists; overwriting private exports is forbidden.")
    if not resolved.parent.is_dir():
        raise ExportError("Output requires an existing destination directory.")
    return resolved


def _windows_private_fd(path: Path) -> int:
    """Create with a protected owner/SYSTEM ACL before any secret bytes exist."""
    import ctypes
    import msvcrt
    from ctypes import wintypes

    advapi = ctypes.WinDLL("advapi32", use_last_error=True)
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.GetCurrentProcess.restype = wintypes.HANDLE
    advapi.OpenProcessToken.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.POINTER(wintypes.HANDLE)]
    advapi.GetTokenInformation.argtypes = [wintypes.HANDLE, ctypes.c_int, wintypes.LPVOID, wintypes.DWORD, ctypes.POINTER(wintypes.DWORD)]
    advapi.ConvertSidToStringSidW.argtypes = [wintypes.LPVOID, ctypes.POINTER(wintypes.LPWSTR)]
    advapi.ConvertStringSecurityDescriptorToSecurityDescriptorW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, ctypes.POINTER(wintypes.LPVOID), ctypes.POINTER(wintypes.DWORD)]
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel.LocalFree.argtypes = [wintypes.LPVOID]
    token = wintypes.HANDLE()
    sid_text = wintypes.LPWSTR()
    descriptor = wintypes.LPVOID()
    try:
        if not advapi.OpenProcessToken(kernel.GetCurrentProcess(), 0x0008, ctypes.byref(token)):
            raise ExportError("Cannot establish a private Windows file ACL.")
        size = wintypes.DWORD()
        advapi.GetTokenInformation(token, 1, None, 0, ctypes.byref(size))
        buffer = ctypes.create_string_buffer(size.value)
        if not advapi.GetTokenInformation(token, 1, buffer, size, ctypes.byref(size)):
            raise ExportError("Cannot establish a private Windows file ACL.")
        sid = ctypes.cast(buffer, ctypes.POINTER(wintypes.LPVOID))[0]
        if not advapi.ConvertSidToStringSidW(sid, ctypes.byref(sid_text)):
            raise ExportError("Cannot establish a private Windows file ACL.")
        sddl = "D:P(A;;FA;;;SY)(A;;FA;;;" + sid_text.value + ")"
        if not advapi.ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, ctypes.byref(descriptor), None):
            raise ExportError("Cannot establish a private Windows file ACL.")

        class SecurityAttributes(ctypes.Structure):
            _fields_ = [("length", wintypes.DWORD), ("descriptor", wintypes.LPVOID), ("inherit", wintypes.BOOL)]

        security = SecurityAttributes(ctypes.sizeof(SecurityAttributes), descriptor, False)
        kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.POINTER(SecurityAttributes), wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
        kernel.CreateFileW.restype = wintypes.HANDLE
        handle = kernel.CreateFileW(str(path), 0x40000000, 0, ctypes.byref(security), 1, 0x80, None)
        if handle == wintypes.HANDLE(-1).value:
            raise ExportError("Private output could not be exclusively created.")
        try:
            return msvcrt.open_osfhandle(handle, os.O_WRONLY | os.O_BINARY)
        except BaseException:
            kernel.CloseHandle(handle)
            raise
    finally:
        if descriptor:
            kernel.LocalFree(descriptor)
        if sid_text:
            kernel.LocalFree(sid_text)
        if token:
            kernel.CloseHandle(token)


def write_private(payload: dict, output: Path, runtime: Path) -> None:
    text = serialized_payload(payload)
    destination = validate_output(output, runtime)
    fd = (_windows_private_fd(destination) if os.name == "nt" else
          os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as stream:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
    except BaseException:
        destination.unlink(missing_ok=True)
        raise


class _SafeParser(argparse.ArgumentParser):
    def error(self, message: str) -> None:
        # argparse normally echoes unknown arguments, which may contain secrets.
        self.exit(2, "Invalid arguments; use --help for the supported options.\n")


def main(argv: list[str] | None = None) -> int:
    parser = _SafeParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, default=DEFAULT_RUNTIME)
    parser.add_argument("--provider", action="append", default=[], metavar="ID", help="Explicit provider allowlist; repeat for each provider.")
    parser.add_argument("--output", type=Path, help="New private JSON file outside Git and the runtime; omission means dry-run.")
    parser.add_argument("--dry-run", action="store_true", help="Validate and print counts only, even when --output is supplied.")
    args = parser.parse_args(argv)
    try:
        payload = build_payload(args.runtime, args.provider)
        dry_run = args.dry_run or args.output is None
        if not dry_run:
            write_private(payload, args.output, args.runtime)
        providers = payload["providers"]
        key_count = sum(len(provider["keys"]) for provider in providers)
        print(f"{'DRY_RUN' if dry_run else 'PRIVATE_EXPORT_CREATED'}: {len(providers)} providers, {key_count} keys; credentials are never printed.")
        return 0
    except ExportError as error:
        print(f"Export refused: {error}", file=sys.stderr)
    except (OSError, ValueError, TypeError, RecursionError):
        print("Export refused: source or destination could not be safely processed; no raw diagnostic data was printed.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
