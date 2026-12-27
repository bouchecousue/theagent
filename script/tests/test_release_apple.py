"""Offline tests. All tools and all credentials are fixtures."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import release_apple as apple


SUBMISSION = "11111111-2222-4333-8444-555555555555"
APP = f"Developer ID Application: Test ({apple.TEAM})"
INSTALLER = f"Developer ID Installer: Test ({apple.TEAM})"


class AppleTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.pkg = self.root / "Test 1.0.pkg"
        self.pkg.write_bytes(b"signed")
        self.state = self.root / "state"
        self.record = self.state / (self.pkg.name + ".json")
        self.key = self.root / "test key.p8"
        self.key.write_text("test-only")
        self.env = dict(zip(apple.KEYS, [str(self.key), "test-key-id", "test-issuer"]))
        env_patch = patch.dict(os.environ, {"HOME": str(self.root)}, clear=True)
        env_patch.start()
        self.addCleanup(env_patch.stop)
        self.calls = []
        self.failure = None
        self.status = "Accepted"
        self.reply_id = SUBMISSION
        self.identities = f'1) A "{APP}"\n2) B "{INSTALLER}"\n3) C "Developer ID Installer: Other (X)"'
        tools = patch.object(subprocess, "run", side_effect=self.fake_run)
        self.run_mock = tools.start()
        self.addCleanup(tools.stop)

    def fake_run(self, args, *, env, stdin, capture_output, timeout):
        self.assertIsInstance(args, list)
        self.assertTrue(capture_output and timeout > 0)
        self.assertEqual(stdin, subprocess.DEVNULL)
        action = args[2] if args[0] == "xcrun" else args[0]
        self.calls.append(action)
        if self.failure == action:
            raise subprocess.TimeoutExpired(args, timeout, stderr=b"private diagnostics")
        result = ""
        if action == "security":
            result = self.identities
        elif action == "submit":
            self.assertNotIn("--wait", args)
            self.assertTrue(self.record.exists())
            result = json.dumps({"id": SUBMISSION})
        elif action == "wait":
            self.assertEqual(args[3], SUBMISSION)
            self.assertEqual(json.loads(self.record.read_text())["id"], SUBMISSION)
            result = json.dumps({"id": self.reply_id, "status": self.status})
        elif action == "staple":
            staged = Path(args[-1])
            self.assertEqual(staged.read_bytes(), b"signed")
            staged.write_bytes(b"stapled")
        elif action in ("validate", "spctl"):
            self.assertEqual(Path(args[-1]).read_bytes(), b"stapled")
        elif action != "history":
            self.fail(f"Unexpected operation: {action}")
        return subprocess.CompletedProcess(args, 0, stdout=result.encode(), stderr=b"")

    def test_explicit_key_and_auto_identities(self):
        os.environ.update(self.env, NOTARY_PROFILE="stale")
        child = apple.configure()
        self.assertEqual(child["SIGNING_IDENTITY"], APP)
        self.assertEqual(child["INSTALLER_IDENTITY"], INSTALLER)
        self.assertNotIn("NOTARY_PROFILE", child)
        self.assertEqual(os.environ["NOTARY_PROFILE"], "stale")
        self.assertNotIn("SIGNING_IDENTITY", os.environ)
        self.assertEqual(self.calls, ["security", "history"])
        self.assertIn(str(self.key), self.run_mock.call_args.args[0])

    def test_private_plist_precedes_profile(self):
        os.environ.update(NOTARY_PROFILE="stale", XDG_CONFIG_HOME=str(self.root))
        p = self.root / "theagent/notary.plist"
        p.parent.mkdir()
        p.write_bytes(plistlib.dumps(dict(keyPath=str(self.key), keyID="test", issuerID="test")))
        p.chmod(0o644)
        with self.assertRaises(RuntimeError):
            apple.configure()
        p.chmod(0o600)
        child = apple.configure()
        self.assertNotIn("NOTARY_PROFILE", child)
        self.assertEqual(child["NOTARY_KEY"], str(self.key))

    def test_profile_and_explicit_identities(self):
        os.environ.update(NOTARY_PROFILE="test", SIGNING_IDENTITY=APP, INSTALLER_IDENTITY=INSTALLER)
        child = apple.configure()
        self.assertEqual(child["NOTARY_PROFILE"], "test")
        self.assertEqual(self.calls, ["history"])
        self.assertIn("--keychain-profile", self.run_mock.call_args.args[0])

    def test_malformed_plist_and_missing_key_fail_locally(self):
        config = self.root / ".config/theagent/notary.plist"
        config.parent.mkdir(parents=True)
        config.write_bytes(b"<plist><dict>")
        config.chmod(0o600)
        with self.assertRaises(RuntimeError):
            apple.configure()
        os.environ.update(self.env)
        self.key.unlink()
        with self.assertRaises(RuntimeError):
            apple.configure()
        self.assertFalse(self.calls)

    def test_partial_key_or_ambiguous_identity_aborts(self):
        os.environ.update(NOTARY_PROFILE="test", NOTARY_KEY_ID="test")
        with self.assertRaises(RuntimeError):
            apple.configure()
        self.assertFalse(self.calls)
        del os.environ["NOTARY_KEY_ID"]
        self.identities += f'\n4) D "{APP}"'
        with self.assertRaisesRegex(RuntimeError, "SIGNING_IDENTITY"):
            apple.configure()
        self.assertEqual(self.calls, ["security"])

    def test_error_redaction(self):
        os.environ.update(self.env)
        self.failure = "history"
        with self.assertRaises(RuntimeError) as error:
            apple.configure()
        self.assertNotIn(str(self.root), str(error.exception))
        self.assertNotIn("test-key-id", str(error.exception))
        self.assertNotIn("private diagnostics", str(error.exception))

    def notarize(self):
        apple.notarize(self.pkg, self.state, self.env)

    def test_success_and_repeat(self):
        self.notarize()
        self.assertEqual(self.calls, ["submit", "wait", "staple", "validate", "spctl"])
        self.assertEqual(self.record.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(self.record.read_text()), {
            "id": SUBMISSION, "status": "Accepted",
            "sha256_before": hashlib.sha256(b"signed").hexdigest(),
            "sha256_after": hashlib.sha256(b"stapled").hexdigest(),
        })
        self.calls.clear()
        self.notarize()
        self.assertEqual(self.calls, ["validate", "spctl"])

    def test_timeout_at_wait_then_at_staple_then_at_gatekeeper(self):
        for action in ("wait", "staple", "spctl"):
            self.failure = action
            with self.assertRaises(RuntimeError):
                self.notarize()
        self.failure = None
        self.notarize()
        self.assertEqual(self.calls, ["submit", "wait", "wait", "staple", "staple",
                                      "validate", "spctl", "validate", "spctl"])

    def test_unknown_submission_never_retried(self):
        self.failure = "submit"
        with self.assertRaises(RuntimeError):
            self.notarize()
        self.failure = None
        with self.assertRaisesRegex(RuntimeError, "historique"):
            self.notarize()
        self.assertEqual(self.calls, ["submit"])

    def test_tool_error_does_not_log_credentials_or_accept(self):
        self.run_mock.side_effect = None
        self.run_mock.return_value = subprocess.CompletedProcess(
            [], 1, stdout=b"private diagnostics", stderr=b"test-key-id")
        with self.assertRaisesRegex(RuntimeError, r"^Apple submit : échec \(code 1\)\.$"):
            self.notarize()
        self.assertNotIn("test-key-id", self.record.read_text())
        self.assertNotIn("private diagnostics", self.record.read_text())

    def test_interruption_before_replacing_the_package(self):
        replace = os.replace

        def interrupt(source, dest):
            if dest == self.pkg:
                raise OSError("interrupted")
            return replace(source, dest)

        with patch.object(os, "replace", side_effect=interrupt):
            with self.assertRaises(RuntimeError):
                self.notarize()
        self.assertEqual(self.pkg.read_bytes(), b"signed")
        self.notarize()
        self.assertEqual(self.calls, ["submit", "wait", "staple", "staple", "validate", "spctl"])

    def test_invalid_state_never_resubmits(self):
        self.state.mkdir()
        self.record.write_text("{")
        with self.assertRaises(RuntimeError):
            self.notarize()
        self.assertFalse(self.calls)

    def test_invalid_is_terminal(self):
        self.status = "Invalid"
        for _ in range(2):
            with self.assertRaises(RuntimeError):
                self.notarize()
        self.assertEqual(self.calls, ["submit", "wait"])

    def test_unrelated_response_cannot_authorize_stapling(self):
        self.reply_id = "aaaaaaaa-2222-4333-8444-555555555555"
        with self.assertRaises(RuntimeError):
            self.notarize()
        self.assertEqual(self.calls, ["submit", "wait"])

    def test_modified_package_not_resubmitted(self):
        self.notarize()
        self.pkg.write_bytes(b"changed")
        self.calls.clear()
        with self.assertRaises(RuntimeError):
            self.notarize()
        self.assertFalse(self.calls)

    def test_separate_record_per_package(self):
        self.notarize()
        other = self.root / "Test 1.0-Installer.pkg"
        other.write_bytes(b"signed")
        self.record = self.state / (other.name + ".json")
        apple.notarize(other, self.state, self.env)
        self.assertEqual(self.calls.count("submit"), 2)
        self.assertEqual(len(list(self.state.glob("*.json"))), 2)


if __name__ == "__main__":
    unittest.main()
