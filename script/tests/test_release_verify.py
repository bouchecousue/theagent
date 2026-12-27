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
        self.archive = self.dist / "TheAgent-1.2.3.zip"
        self.feed = self.dist / "appcast.xml"
        self.packages.extend([self.archive, self.feed])
        for package in self.packages:
            package.write_bytes(package.name.encode())
        self.sums = self.dist / "SHA256SUMS"
        self.sums.write_text("".join(
            hashlib.sha256(pkg.read_bytes()).hexdigest() + "  " + pkg.name + "\n"
            for pkg in reversed(self.packages)))

    def test_legacy_manifest_still_accepted(self):
        older = [self.dist / f"TheAgent-1.0.10{suffix}.pkg" for suffix in ("", "-Jamf")]
        for app, old in zip(self.packages, older):
            app.rename(old)
        self.sums.write_text("".join(
            hashlib.sha256(pkg.read_bytes()).hexdigest() + "  " + pkg.name + "\n" for pkg in older))
        self.assertEqual(check._check_files(self.dist, self.root, "1.0.10"), older)

    def test_missing_update_is_rejected(self):
        self.archive.unlink()
        with self.assertRaisesRegex(RuntimeError, "distribution"):
            check.verify(self.dist, self.root, "1.2.3", 9)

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

    def test_only_versioned_sparkle_links_allowed(self):
        app = self.root / "TheAgent.app"
        framework = app / check.FRAMEWORK
        version = framework / "Versions/B"
        version.mkdir(parents=True)
        (version / "Sparkle").write_bytes(b"binary")
        (framework / "Versions/Current").symlink_to("B")
        link = framework / "Sparkle"
        link.symlink_to("Versions/Current/Sparkle")
        check._check_tree(self.root, app)
        original = check._tree(app)
        for target in ("Versions/B/Sparkle", str(version / "Sparkle"), "../../../LICENSE"):
            link.unlink()
            link.symlink_to(target)
            self.assertNotEqual(original, check._tree(app))
            with self.assertRaisesRegex(RuntimeError, "Lien symbolique"):
                check._check_tree(self.root, app)

    def test_sparkle_policy_must_match_source_and_application(self):
        info = {
            "SUPublicEDKey": PUBLIC_KEY, "SUFeedURL": check.RELEASES + "/latest/download/appcast.xml",
            "SURequireSignedFeed": True, "SUVerifyUpdateBeforeExtraction": True,
            "SURequireFeedBundleIdentifier": True, "SUSignedFeedFailureExpirationInterval": 0,
            "SUAllowsKeyRotationBeforeExtraction": False, "SUAllowsPackageUpdates": False,
            "SUEnableAutomaticChecks": False, "SUAutomaticallyUpdate": False,
        }
        source = self.root / "Support/Info.plist"
        app = self.dist / "Contents/Info.plist"
        for file in (source, app):
            file.parent.mkdir()
            file.write_bytes(plistlib.dumps(info))
        self.assertEqual(check._sparkle_key(self.dist, self.root), PUBLIC_KEY)
        for key, wrong in (("SURequireSignedFeed", False), ("SUFeedURL", "https://example.invalid"),
                           ("SURequireFeedBundleIdentifier", False), ("SUPublicEDKey", "changed"),
                           ("SUAllowsPackageUpdates", 0), ("SUSignedFeedFailureExpirationInterval", 1)):
            app.write_bytes(plistlib.dumps({**info, key: wrong}))
            with self.assertRaisesRegex(RuntimeError, "Sparkle"):
                check._sparkle_key(self.dist, self.root)

    def test_reject_wrong_feed_metadata_before_verifying(self):
        self.archive.write_bytes(b"synthetic archive")
        for old, new in (("theagent</", "wrongapp</"), ("1.2.3.zip", "1.2.4.zip"),
                         (">9</", ">8</"), (">1.2.3<", ">1.2.4<"), ("17", "18"),
                         ("14.0", "16.0"), ("length: 777", "length: 999")):
            with self.subTest(old=old), patch.object(check, "_run") as tool:
                self.feed.write_text(FEED.replace(old, new))
                with self.assertRaises(RuntimeError):
                    check._feed(self.feed, self.archive, PUBLIC_KEY, "1.2.3", 9)
                tool.assert_not_called()

    def test_only_the_stapled_ticket_may_differ_between_apps(self):
        packaged = self.root / "pkg/TheAgent.app"
        zipped = self.root / "zip/TheAgent.app"
        binary = Path("Contents/MacOS/TheAgent")
        for app in (packaged, zipped):
            (app / binary).parent.mkdir(parents=True)
            (app / binary).write_bytes(b"identical executable")
        (zipped / "Contents/CodeResources").write_bytes(b"ticket")
        with patch.object(check, "_sparkle_key"), patch.object(check, "_framework"), \
                patch.object(check, "_feed"), patch.object(check, "_application"), \
                patch.object(check, "_run", return_value=b"source=Notarized Developer ID"):
            args = packaged, self.archive, self.feed, zipped.parent, self.root, "1.2.3", 9
            check._update(*args)
            (zipped / binary).write_bytes(b"changed executable")
            with self.assertRaisesRegex(RuntimeError, "Applications différentes"):
                check._update(*args)

    @unittest.skipUnless(sys.platform == "darwin", "Requires macOS CryptoKit")
    def test_verify_sparkle_signatures_without_keychain(self):
        self.archive.write_bytes(b"synthetic archive")
        self.feed.write_text(FEED)
        check._feed(self.feed, self.archive, PUBLIC_KEY, "1.2.3", 9)
        self.feed.write_text(FEED.replace("<title>TheAgent", "<title>TheAgEnt"))
        with self.assertRaises(RuntimeError):
            check._feed(self.feed, self.archive, PUBLIC_KEY, "1.2.3", 9)
        self.feed.write_text(FEED)
        self.archive.write_bytes(b"synthetic Archive")
        with self.assertRaises(RuntimeError):
            check._feed(self.feed, self.archive, PUBLIC_KEY, "1.2.3", 9)


# sign_update 2.11.1, ephemeral test key, payload b"synthetic archive".
PUBLIC_KEY = "eRTrhY+pPzF3xaZdbWNTkY2HFS9z3W3WtlA8aNYlmYU="
FEED = """<?xml version='1.0' encoding='utf-8'?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>TheAgent</title>
    <sparkle:bundleIdentifier>fr.bouchecousue.theagent</sparkle:bundleIdentifier>
    <item>
      <title>TheAgent 1.2.3</title>
      <sparkle:version>9</sparkle:version>
      <sparkle:shortVersionString>1.2.3</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/bouchecousue/theagent/releases/download/v1.2.3/TheAgent-1.2.3.zip" length="17" type="application/octet-stream" sparkle:edSignature="iXH9hjhCMpj29JYsNaXwRdB2qjUDmKLdUlVoQVegmLJJhJu9+eWyFM59NSezagVJxY+2ImZdOpUwQoyxKcPHCQ==" />
    </item>
  </channel>
</rss><!-- sparkle-signatures:
edSignature: w9oCcffvUpSXSCIXu8LK3w8hPKdcd/NSCsp4FgsaAe2TsH9PJOUzakHr1FyCnNOPKe3hG7LZw4z7dar9h8DbAg==
length: 777
-->
"""


if __name__ == "__main__":
    unittest.main()
