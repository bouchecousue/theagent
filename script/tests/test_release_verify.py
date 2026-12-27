"""Portable, synthetic tests. No credentials, Apple submissions or signed packages."""
import hashlib
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import release_verify as check


class ReleaseVerificationTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.dist = self.root / "dist"
        self.dist.mkdir()
        for folder in (self.root, self.dist):
            (folder / "LICENSE").write_bytes(b"test license")
        self.packages = [self.dist / f"TheAgent-1.2.3{suffix}.pkg" for suffix in ("", "-Jamf")]
        for package in self.packages:
            package.write_bytes(package.name.encode())
        self.sums = self.dist / "SHA256SUMS"
        self.sums.write_text("".join(
            hashlib.sha256(pkg.read_bytes()).hexdigest() + "  " + pkg.name + "\n"
            for pkg in reversed(self.packages)))

    def test_exact_manifest_independent_of_order(self):
        self.assertEqual(check._check_files(self.dist, self.root, "1.2.3"), self.packages)
        self.sums.write_text(self.sums.read_text() * 2)
        with self.assertRaisesRegex(RuntimeError, "Empreintes"):
            check.verify(self.dist, self.root, "1.2.3", 9)

    def test_corruption_stops_before_apple_tools(self):
        for pkg in self.packages:
            with self.subTest(pkg=pkg.name), patch.object(check, "_run") as tool:
                pkg.write_bytes(b"corrupt")
                with self.assertRaisesRegex(RuntimeError, "Empreintes"):
                    check.verify(self.dist, self.root, "1.2.3", 9)
                tool.assert_not_called()
                pkg.write_bytes(pkg.name.encode())

    def test_license_must_match(self):
        (self.dist / "LICENSE").write_bytes(b"different")
        with self.assertRaisesRegex(RuntimeError, "Licence"):
            check.verify(self.dist, self.root, "1.2.3", 9)

    def test_apple_failures_do_not_leak_details(self):
        failure = subprocess.CompletedProcess([], 1, b"private", b"/private/signer")
        for effect in (failure, OSError("/private/signer")):
            with patch.object(subprocess, "run", side_effect=[effect]):
                with self.assertRaises(RuntimeError) as err:
                    check.verify(self.dist, self.root, "1.2.3", 9)
                self.assertNotIn("private", str(err.exception))

    def test_other_team_rejected_before_expansion(self):
        with patch.object(check, "_run", return_value=b"1. Developer ID Installer: Test (OTHER)") as tool:
            with self.assertRaisesRegex(RuntimeError, "Signature"):
                check.verify(self.dist, self.root, "1.2.3", 9)
            self.assertEqual(tool.call_count, 1)

    def test_only_one_architecture(self):
        with patch.object(check, "_run", return_value=b"arm64"):
            with self.assertRaisesRegex(RuntimeError, "universel"):
                check._code(None, None, {})

    def test_entitlements_checked_for_both_slices(self):
        rights = {"example": True}
        results = [b"x86_64 arm64", b"", b"(runtime)", plistlib.dumps(rights),
                   b"(runtime)", plistlib.dumps({})]
        with patch.object(check, "_run", side_effect=results):
            with self.assertRaisesRegex(RuntimeError, "Droits"):
                check._code(None, None, rights)

    def test_wrong_build(self):
        node = {"id": check.APP, "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "9"}
        check._bundle(node, "1.2.3", 9)
        with self.assertRaisesRegex(RuntimeError, "Version"):
            check._bundle(node, "1.2.3", 10)

    def test_embedded_component_includes_permissions_and_bytes(self):
        original = check._tree(self.dist)
        self.packages[0].chmod(0o755)
        self.assertNotEqual(original, check._tree(self.dist))
        original = check._tree(self.dist)
        self.packages[1].write_bytes(b"other")
        self.assertNotEqual(original, check._tree(self.dist))


if __name__ == "__main__":
    unittest.main()
