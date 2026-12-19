from __future__ import annotations

import contextlib
import copy
import importlib.util
import io
import json
import os
import stat
import subprocess
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "export_provider_config.py"
SPEC = importlib.util.spec_from_file_location("export_provider_config", SCRIPT)
exporter = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(exporter)


class ExportProviderConfigTests(unittest.TestCase):
    def setUp(self):
        # All credentials are fake; no real runtime or provider is accessed.
        self.temp = tempfile.TemporaryDirectory(prefix="cloudcode-export-test-", dir=SCRIPT.parents[2])
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.runtime = self.root / "runtime"
        self.runtime.mkdir()
        (self.runtime / ".secrets").mkdir()
        self.secret_a = "fake-provider-secret-alpha"
        self.secret_b = "fake-provider-secret-beta"
        self.row = {"id": "sample", "label": "Example Provider", "enabled": True,
                    "base_url": "https://api.example.test/v1", "auth_mode": "bearer",
                    "models": ["provider-union-must-not-leak"],
                    "protocols": ["openai_chat", "openai_responses"],
                    "key_capabilities": {
                        exporter.fingerprint(self.secret_a): {"models": ["model-a"], "protocols": ["openai_chat"], "auth_mode": "bearer", "stale": False, "status": "ok"},
                        exporter.fingerprint(self.secret_b): {"models": ["model-b"], "protocols": ["openai_responses"], "auth_mode": "bearer", "stale": False}}}
        self.save_registry()
        (self.runtime / ".secrets" / "custom-sample.key").write_text(self.secret_a + "\n", encoding="utf-8")
        (self.runtime / ".secrets" / "custom-sample-extra.keys").write_text("# comment\n" + self.secret_b + "," + self.secret_a + "\n", encoding="utf-8")

    def save_registry(self, rows=None):
        (self.runtime / "custom_providers.json").write_text(json.dumps({"providers": [self.row] if rows is None else rows}), encoding="utf-8")

    def payload(self, ids=None):
        return exporter.build_payload(self.runtime, ["sample"] if ids is None else ids)

    def run_cli(self, *args):
        stdout, stderr = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            result = exporter.main(["--runtime", str(self.runtime), *args])
        for secret in (self.secret_a, self.secret_b):
            self.assertNotIn(secret, stdout.getvalue() + stderr.getvalue())
        return result, stdout.getvalue(), stderr.getvalue()

    def test_mobile_limits_are_enforced_before_export(self):
        with self.assertRaises(exporter.ExportError):
            self.payload([f"provider-{index}" for index in range(65)])
        with self.assertRaises(exporter.ExportError):
            exporter.make_provider(self.row, [f"fake-key-{index}" for index in range(33)])
        self.row["key_capabilities"][exporter.fingerprint(self.secret_a)]["models"] = [f"model-{index}" for index in range(4097)]
        self.save_registry()
        with self.assertRaises(exporter.ExportError):
            self.payload()

    def test_utf8_label_and_oversized_serialized_file_are_rejected(self):
        self.row["label"] = "中" * 200
        self.save_registry()
        with self.assertRaises(exporter.ExportError):
            self.payload()
        output = self.root / "oversized.json"
        with self.assertRaises(exporter.ExportError):
            exporter.write_private({"data": "x" * 1_048_576}, output, self.runtime)
        self.assertFalse(output.exists())

    def test_internal_key_whitespace_does_not_create_unimportable_export(self):
        (self.runtime / ".secrets" / "custom-sample.key").write_text("fake key with spaces", encoding="utf-8")
        with self.assertRaises(exporter.ExportError):
            self.payload()

    def directory_link(self, link, target):
        self.assertTrue(link.is_relative_to(self.root))
        self.assertTrue(target.is_relative_to(self.root))
        try:
            link.symlink_to(target, target_is_directory=True)
        except OSError:
            if os.name != "nt":
                raise
            env = dict(os.environ, CLOUDCODE_TEST_LINK=str(link), CLOUDCODE_TEST_TARGET=str(target))
            subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                            "New-Item -ItemType Junction -Path $env:CLOUDCODE_TEST_LINK -Target $env:CLOUDCODE_TEST_TARGET -ErrorAction Stop | Out-Null"],
                           env=env, check=True, capture_output=True, timeout=20)
        self.addCleanup(lambda: os.rmdir(link) if getattr(link, "is_junction", lambda: False)() else link.unlink())

    def test_fingerprint_matches_sha256_known_vector(self):
        self.assertEqual(exporter.fingerprint("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    def test_schema_and_key_scopes(self):
        result = self.payload()
        self.assertEqual(result["schemaVersion"], 2)
        self.assertIsNotNone(datetime.fromisoformat(result["generatedAt"]).tzinfo)
        provider = result["providers"][0]
        self.assertEqual(set(provider), {"providerID", "displayName", "baseURL", "protocols", "preferredProtocol", "authMode", "models", "keys"})
        self.assertEqual(provider["providerID"], "imported-sample")
        self.assertEqual(provider["models"], ["model-a", "model-b"])
        self.assertEqual(provider["protocols"], ["openai_chat", "openai_responses"])
        self.assertEqual(provider["preferredProtocol"], "openai_chat")
        for index, (key, secret, model, protocol) in enumerate(zip(provider["keys"], [self.secret_a, self.secret_b], ["model-a", "model-b"], ["openai_chat", "openai_responses"]), 1):
            self.assertEqual(key, {"slotID": f"slot-{index}", "label": f"Key {index}", "secret": secret, "fingerprint": exporter.fingerprint(secret), "models": [model], "protocols": [protocol]})

    def test_explicit_allowlist_and_deduplication(self):
        unrelated = copy.deepcopy(self.row)
        unrelated.update(id="unselected", enabled=False, base_url="http://localhost")
        self.save_registry([self.row, unrelated])
        self.assertEqual(len(self.payload(["sample", "sample"])["providers"]), 1)
        with self.assertRaises(exporter.ExportError):
            self.payload([])
        with self.assertRaises(exporter.ExportError):
            self.payload(["unknown"])

    def test_disabled_and_duplicate_provider_fail(self):
        self.row["enabled"] = False
        self.save_registry()
        with self.assertRaises(exporter.ExportError):
            self.payload()
        self.row["enabled"] = True
        self.save_registry([self.row, self.row])
        with self.assertRaises(exporter.ExportError):
            self.payload()

    def test_native_id_escape_and_injection_fail_before_source_read(self):
        for provider_id in ("../sample", "..", "sample/other", "sample\\other", "sample:other", "sample\nother", "$(whoami)", "--all"):
            with self.subTest(provider_id=provider_id), mock.patch.object(Path, "read_text", side_effect=AssertionError("must not read")):
                with self.assertRaises(exporter.ExportError):
                    self.payload([provider_id])

    def test_missing_stale_and_failed_key_catalogs_are_not_union_fallback(self):
        original = copy.deepcopy(self.row)
        mutations = [lambda scope: scope.pop("models"), lambda scope: scope.update(models=[]),
                     lambda scope: scope.pop("protocols"), lambda scope: scope.update(stale=True),
                     lambda scope: scope.update(stale="false"), lambda scope: scope.update(status="error"),
                     lambda scope: scope.update(protocols=["gemini"]), lambda scope: scope.update(auth_mode="oauth")]
        for mutation in mutations:
            self.row = copy.deepcopy(original)
            mutation(self.row["key_capabilities"][exporter.fingerprint(self.secret_a)])
            self.save_registry()
            with self.assertRaises(exporter.ExportError):
                self.payload()
        self.row = copy.deepcopy(original)
        del self.row["key_capabilities"][exporter.fingerprint(self.secret_a)]
        self.save_registry()
        with self.assertRaises(exporter.ExportError):
            self.payload()

    def test_legacy_catalog_requires_explicit_models_and_protocols(self):
        del self.row["key_capabilities"]
        self.save_registry()
        self.assertEqual(self.payload()["providers"][0]["keys"][0]["models"], self.row["models"])
        del self.row["models"]
        self.save_registry()
        with self.assertRaises(exporter.ExportError):
            self.payload()

    def test_auth_scope_must_be_unambiguous(self):
        scope = self.row["key_capabilities"][exporter.fingerprint(self.secret_b)]
        scope["auth_mode"] = "x-api-key"
        self.save_registry()
        with self.assertRaises(exporter.ExportError):
            self.payload()
        for scope in self.row["key_capabilities"].values():
            scope["auth_mode"] = "both"
        self.save_registry()
        self.assertEqual(self.payload()["providers"][0]["authMode"], "both")

    def test_invalid_urls_and_loopback_relays_fail(self):
        invalid = ["http://api.example.test/v1", "https://localhost/v1", "https://api.localhost/v1",
                   "https://127.2.3.4/v1", "https://0.0.0.0/v1", "https://[::1]/v1", "https://[::]/v1",
                   "https://[::ffff:127.0.0.1]/v1", "https://user:password@example.test/v1",
                   "https://api.example.test/v1?key=fake", "https://api.example.test/v1?",
                   "https://api.example.test/v1#fragment", "https://2130706433/v1", "https://0177.0.0.1/v1",
                   "https://0x7f000001/v1", "https://api.example.test:99999/v1", "https://api.example.test:0/v1",
                   "https://api.example.test\\@localhost/v1", "https://api.example.test/ white"]
        for url in invalid:
            with self.subTest(url=url), self.assertRaises(exporter.ExportError):
                exporter.validate_base_url(url)
        self.assertEqual(exporter.validate_base_url("https://api.example.test/v1/"), "https://api.example.test/v1")

    def test_builtin_tab_metadata_is_required(self):
        (self.runtime / ".secrets" / "tabitoken.key").write_text(self.secret_a, encoding="utf-8")
        with self.assertRaises(exporter.ExportError):
            self.payload(["tabitoken"])
        self.row["id"] = "tabitoken"
        self.save_registry()
        self.assertEqual(self.payload(["tabitoken"])["providers"][0]["providerID"], "imported-tabitoken")

    def test_missing_keys_and_secret_control_characters_fail(self):
        for path in (self.runtime / ".secrets").iterdir():
            path.write_text("# no key", encoding="utf-8")
        with self.assertRaises(exporter.ExportError):
            self.payload()
        (self.runtime / ".secrets" / "custom-sample.key").write_text("fake\x00key", encoding="utf-8")
        with self.assertRaises(exporter.ExportError):
            self.payload()

    def test_source_symlink_escape_is_refused(self):
        secrets_dir = self.runtime / ".secrets"
        for key_file in secrets_dir.iterdir():
            key_file.unlink()
        secrets_dir.rmdir()
        outside = self.root / "outside-secrets"
        outside.mkdir()
        (outside / "custom-sample.key").write_text(self.secret_a, encoding="utf-8")
        self.directory_link(secrets_dir, outside)
        with self.assertRaises(exporter.ExportError):
            self.payload()

    def test_default_and_explicit_dry_run_have_no_plaintext_output(self):
        result, output, errors = self.run_cli("--provider", "sample")
        self.assertEqual(result, 0, errors)
        self.assertIn("DRY_RUN: 1 providers, 2 keys", output)
        destination = self.root / "dry-run.json"
        result, _, errors = self.run_cli("--provider", "sample", "--dry-run", "--output", str(destination))
        self.assertEqual(result, 0, errors)
        self.assertFalse(destination.exists())
        self.assertEqual(self.run_cli()[0], 1)

    def test_error_diagnostics_do_not_expose_input(self):
        self.row["base_url"] = "https://" + self.secret_a + "@api.example.test"
        self.save_registry()
        self.assertEqual(self.run_cli("--provider", "sample")[0], 1)
        (self.runtime / "custom_providers.json").write_text('{"bad": ' + self.secret_b, encoding="utf-8")
        self.assertEqual(self.run_cli("--provider", "sample")[0], 1)
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors), self.assertRaises(SystemExit):
            exporter.main(["--unknown=" + self.secret_a])
        self.assertNotIn(self.secret_a, errors.getvalue())

    def test_runtime_and_git_output_destinations_are_refused(self):
        for destination in (self.runtime / "out.json", self.runtime / ".secrets" / "out.json"):
            with self.assertRaises(exporter.ExportError):
                exporter.write_private(self.payload(), destination, self.runtime)
            self.assertFalse(destination.exists())
        for marker_is_dir in (False, True):
            repo = self.root / ("repo-dir" if marker_is_dir else "repo-file")
            nested = repo / "ignored" / "nested"
            nested.mkdir(parents=True)
            marker = repo / ".git"
            marker.mkdir() if marker_is_dir else marker.write_text("gitdir: elsewhere", encoding="utf-8")
            with self.assertRaises(exporter.ExportError):
                exporter.write_private(self.payload(), nested / "export.json", self.runtime)

    def test_output_symlink_is_refused(self):
        target = self.root / "target"
        target.mkdir()
        link = self.root / "linked"
        self.directory_link(link, target)
        with self.assertRaises(exporter.ExportError):
            exporter.write_private(self.payload(), link / "export.json", self.runtime)
        self.assertFalse((target / "export.json").exists())

    def test_alternate_data_stream_output_is_refused(self):
        with self.assertRaises(exporter.ExportError):
            exporter.validate_output(self.root / "existing.json:hidden", self.runtime)

    @unittest.skipUnless(os.name == "nt", "Windows ACL check")
    def test_windows_output_has_protected_private_acl(self):
        import ctypes
        from ctypes import wintypes

        destination = self.root / "acl.json"
        exporter.write_private(self.payload(), destination, self.runtime)
        advapi = ctypes.WinDLL("advapi32", use_last_error=True)
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        advapi.GetFileSecurityW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.LPVOID, wintypes.DWORD, ctypes.POINTER(wintypes.DWORD)]
        advapi.ConvertSecurityDescriptorToStringSecurityDescriptorW.argtypes = [wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD, ctypes.POINTER(wintypes.LPWSTR), ctypes.POINTER(wintypes.DWORD)]
        kernel.LocalFree.argtypes = [wintypes.LPVOID]
        size = wintypes.DWORD()
        advapi.GetFileSecurityW(str(destination), 4, None, 0, ctypes.byref(size))
        buffer = ctypes.create_string_buffer(size.value)
        self.assertTrue(advapi.GetFileSecurityW(str(destination), 4, buffer, size, ctypes.byref(size)))
        sddl = wintypes.LPWSTR()
        try:
            self.assertTrue(advapi.ConvertSecurityDescriptorToStringSecurityDescriptorW(buffer, 1, 4, ctypes.byref(sddl), None))
            self.assertTrue(sddl.value.startswith("D:P"), "ACL must block inherited entries")
            self.assertEqual(sddl.value.count("(A;;FA;;;"), 2)
            self.assertIn("(A;;FA;;;SY)", sddl.value)
            self.assertRegex(sddl.value, r"\(A;;FA;;;S-1-5-21-[0-9-]+\)")
        finally:
            if sddl:
                kernel.LocalFree(sddl)

    def test_new_external_output_is_private_and_never_overwritten(self):
        destination = self.root / "private.json"
        result, output, errors = self.run_cli("--provider", "sample", "--output", str(destination))
        self.assertEqual(result, 0, errors)
        self.assertIn("PRIVATE_EXPORT_CREATED", output)
        exported = json.loads(destination.read_text(encoding="utf-8"))
        self.assertEqual(exported["providers"][0]["keys"][0]["secret"], self.secret_a)
        if os.name != "nt":
            self.assertEqual(stat.S_IMODE(destination.stat().st_mode), 0o600)
        before = destination.read_bytes()
        self.assertEqual(self.run_cli("--provider", "sample", "--output", str(destination))[0], 1)
        self.assertEqual(destination.read_bytes(), before)
        with self.assertRaises(exporter.ExportError):
            exporter.validate_output(self.root / "missing" / "export.json", self.runtime)


if __name__ == "__main__":
    unittest.main()
