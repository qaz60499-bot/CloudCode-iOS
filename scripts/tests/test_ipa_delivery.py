from pathlib import Path
import json
import plistlib
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ipa_delivery import inspect_ipa, validate_bundle, SCAN_CHUNK_BYTES, MAX_METADATA_BYTES

SHA = "a" * 40


class IPADeliveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.ipa = self.root / "CloudCode-build174.ipa"

    def make_ipa(self, extra=None, build="174", share_build="174", source=SHA):
        app = "Payload/CloudCode.app/"
        info = {"CFBundleIdentifier": "com.cloudcode.ios", "CFBundleVersion": build, "CFBundleShortVersionString": "1.1.0", "CloudCodeSourceCommit": source}
        share = {"CFBundleIdentifier": "com.cloudcode.ios.share", "CFBundleVersion": share_build, "NSExtension": {"NSExtensionPointIdentifier": "com.apple.share-services"}}
        with zipfile.ZipFile(self.ipa, "w") as archive:
            archive.writestr(app + "Info.plist", plistlib.dumps(info))
            archive.writestr(app + "PlugIns/CloudCodeShareExtension.appex/Info.plist", plistlib.dumps(share))
            for name in ("CloudCode", "CloudCodeRootHelper", "CloudCodeVisionHelper", "PlugIns/CloudCodeShareExtension.appex/CloudCodeShareExtension"):
                archive.writestr(app + name, b"synthetic package fixture")
            for name, data in (extra or {}).items():
                archive.writestr(name, data)

    def write_manifest(self):
        result = inspect_ipa(self.ipa, source_sha=SHA, build="174") | {"sourceRunID": "123"}
        self.ipa.with_suffix(".manifest.json").write_text(json.dumps(result), encoding="utf-8")

    def test_clean_package_manifest_binds_source_build_hash_run(self):
        self.make_ipa()
        self.write_manifest()
        result = validate_bundle(self.root, SHA, "174", "123")
        self.assertEqual(result["sourceSHA"], SHA)
        self.assertFalse(result["providerCredentialsIncluded"])

    def test_changed_archive_rejected_after_manifest(self):
        self.make_ipa()
        self.write_manifest()
        self.make_ipa({"Payload/CloudCode.app/new.txt": b"changed"})
        with self.assertRaisesRegex(ValueError, "hash mismatch"):
            validate_bundle(self.root, SHA, "174", "123")

    def test_wrong_commit_build_or_run_rejected(self):
        self.make_ipa()
        self.write_manifest()
        for sha, build, run in [("b" * 40, "174", "123"), (SHA, "175", "123"), (SHA, "174", "124")]:
            with self.subTest(sha=sha, build=build, run=run), self.assertRaises(ValueError):
                validate_bundle(self.root, sha, build, run)

    def test_bootstrap_rejected_even_without_key(self):
        self.make_ipa({"Payload/CloudCode.app/CloudCode-Provider-Bootstrap.json": b"{}"})
        with self.assertRaisesRegex(ValueError, "credential-bearing file"):
            inspect_ipa(self.ipa)

    def test_nested_arbitrary_secret_rejected(self):
        self.make_ipa({"Payload/CloudCode.app/resource.json": b'{"providers":[{"keys":[{"secret":"synthetic-value"}]}]}'})
        with self.assertRaisesRegex(ValueError, "nonempty credential"):
            inspect_ipa(self.ipa)

    def test_key_shaped_binary_material_rejected(self):
        self.make_ipa({"Payload/CloudCode.app/data.bin": b"prefix\x00sk-" + b"x" * 30})
        with self.assertRaisesRegex(ValueError, "API-key-shaped"):
            inspect_ipa(self.ipa)

    def test_key_crossing_binary_scan_boundary_rejected(self):
        payload = b"x" * (SCAN_CHUNK_BYTES - 4) + b"\x00sk-" + b"x" * 30
        self.make_ipa({"Payload/CloudCode.app/data.bin": payload})
        with self.assertRaisesRegex(ValueError, "API-key-shaped"):
            inspect_ipa(self.ipa)

    def test_oversized_structured_resource_rejected_before_parsing(self):
        self.make_ipa({"Payload/CloudCode.app/resource.json": b" " * (MAX_METADATA_BYTES + 1)})
        with self.assertRaisesRegex(ValueError, "bounded metadata"):
            inspect_ipa(self.ipa)

    def test_pfx_private_identity_rejected(self):
        self.make_ipa({"Payload/CloudCode.app/identity.pfx": b"synthetic"})
        with self.assertRaisesRegex(ValueError, "credential-bearing file"):
            inspect_ipa(self.ipa)

    def test_extension_build_mismatch_rejected(self):
        self.make_ipa(share_build="173")
        with self.assertRaisesRegex(ValueError, "build numbers differ"):
            inspect_ipa(self.ipa)

    def test_missing_source_stamp_rejected(self):
        self.make_ipa(source="")
        with self.assertRaisesRegex(ValueError, "source commit"):
            inspect_ipa(self.ipa)

    def test_archive_path_traversal_rejected(self):
        self.make_ipa({"../outside": b"payload"})
        with self.assertRaisesRegex(ValueError, "unsafe ZIP entry"):
            inspect_ipa(self.ipa)

    def test_manifest_cannot_claim_another_filename(self):
        self.make_ipa()
        self.write_manifest()
        manifest = self.ipa.with_suffix(".manifest.json")
        data = json.loads(manifest.read_text())
        data["ipaName"] = "other.ipa"
        manifest.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, "hash mismatch"):
            validate_bundle(self.root, SHA, "174", "123")


if __name__ == "__main__":
    unittest.main()
