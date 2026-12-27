"""Rehearse ZIP notarization and feed signing with no Apple or Keychain access."""
import base64
import json
from pathlib import Path
import plistlib
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import release_sparkle as sparkle


VERSION = "1.0.11"
BUILD = 12
NAME = "TheAgent-1.0.11.zip"
ID = "11111111-2222-4333-8444-555555555555"
SIG = base64.b64encode(b"a" * 64).decode()


class SparkleTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)
        self.dist = self.work / "dist"
        self.app = self.work / "TheAgent.app"
        self.record = self.work / "apple/TheAgent.zip.json"
        (self.app / "Contents").mkdir(parents=True)
        self.info = plistlib.dumps(dict(CFBundleIdentifier=sparkle.BUNDLE,
                                       CFBundleVersion=str(BUILD), CFBundleShortVersionString=VERSION))
        (self.app / "Contents/Info.plist").write_bytes(self.info)
        self.env = {"NOTARY_PROFILE": "offline", "SPARKLE_BIN": "/mock/bin",
                    "SPARKLE_ACCOUNT": "offline.signing"}
        self.commands = []
        self.submissions = []
        self.failure = None
        self.status = "Accepted"
        for attr, method in (("_run", self.run_tool), ("_notary", self.notary)):
            mocked = patch.object(sparkle.apple, attr, side_effect=method)
            mocked.start()
            self.addCleanup(mocked.stop)
        sparkle.stage_app(self.app, self.work)

    def notary(self, operation, target, env):
        self.submissions.append(operation)
        record = json.loads(self.record.read_bytes())
        if operation == "submit":
            self.assertEqual(record["status"], "Submitting")
            self.assertEqual(target.read_bytes(), self.info)
        else:
            self.assertEqual(target, record["id"])
        if operation == self.failure:
            raise RuntimeError("offline timeout")
        return ID, self.status if operation == "wait" else "In Progress"

    def run_tool(self, args, env, action):
        self.commands.append(args)
        if args[0] == "/usr/bin/ditto":
            source, target = map(Path, args[-2:])
            if args[1] == "-c":
                self.assertEqual(args[1:-2], ["-c", "-k", "--sequesterRsrc", "--keepParent"])
                ticket = b"ticket" if (source / "Contents/CodeResources").exists() else b""
                target.write_bytes((source / "Contents/Info.plist").read_bytes() + ticket)
            elif args[1] == "-x":
                contents = target / "TheAgent.app/Contents"
                contents.mkdir(parents=True)
                (contents / "Info.plist").write_bytes(source.read_bytes())
            else:
                shutil.copytree(source, target)
        elif args[:2] == ["xcrun", "stapler"]:
            self.assertEqual(Path(args[-1]).name, "TheAgent.app")
            ticket = Path(args[-1]) / "Contents/CodeResources"
            if args[2] == self.failure:
                raise RuntimeError("stapling failed")
            if args[2] == "staple":
                ticket.write_bytes(b"ticket")
            else:
                self.assertTrue(ticket.exists())
        elif args[0] == "/mock/bin/sign_update":
            self.assertEqual(args[1:3], ["--account", "offline.signing"])
            if args[3] == "-p":
                self.assertTrue(Path(args[4]).read_bytes().endswith(b"ticket"))
                return SIG + "\n"
            if args[3] == "--verify":
                if len(args) == 6:
                    self.assertEqual(args[5], SIG)
                else:
                    self.assertIn(b"<!-- fixture -->", Path(args[4]).read_bytes())
            else:
                if self.failure == "sign":
                    raise RuntimeError("sign failed")
                with Path(args[3]).open("ab") as out:
                    out.write(b"<!-- fixture -->")
        elif args[0] not in ("/usr/bin/codesign", "/usr/sbin/spctl"):
            self.fail("Unexpected subprocess")
        return ""

    def prepare(self):
        sparkle.prepare(self.work, self.dist, VERSION, BUILD, self.env)

    def test_signed_stapled_archive_and_feed(self):
        self.prepare()
        self.assertEqual(self.submissions, ["submit", "wait"])
        self.assertEqual((self.dist / NAME).read_bytes(), self.info + b"ticket")
        for app in (self.app, self.work / "sparkle/TheAgent.app"):
            self.assertFalse((app / "Contents/CodeResources").exists())
        channel = ET.parse(self.dist / "appcast.xml").find("channel")
        ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
        self.assertEqual(channel.findtext(ns + "bundleIdentifier"), "fr.bouchecousue.theagent")
        item = channel.find("item")
        self.assertEqual(item.findtext(ns + "version"), "12")
        self.assertEqual(item.findtext(ns + "shortVersionString"), VERSION)
        self.assertEqual(item.findtext(ns + "minimumSystemVersion"), "14.0")
        self.assertIsNone(item.find(ns + "releaseNotesLink"))
        self.assertEqual(item.find("enclosure").attrib, {
            "type": "application/octet-stream", "length": str(len(self.info) + 6),
            ns + "edSignature": SIG,
            "url": "https://github.com/bouchecousue/theagent/releases/download/v1.0.11/" + NAME})
        self.assertTrue(any(c[0].endswith("spctl") and "execute" in c for c in self.commands))

    def test_local_feed_and_interrupted_signing(self):
        self.prepare()
        url = "http://127.0.0.1:8080/" + NAME + "?a=2&b=3"
        feed = sparkle.build_feed(self.dist, VERSION, BUILD, self.env, download_url=url)
        self.assertEqual(ET.parse(feed).find("channel/item/enclosure").get("url"), url)
        signed = feed.read_bytes()
        self.failure = "sign"
        with self.assertRaises(RuntimeError):
            self.prepare()
        self.assertEqual(feed.read_bytes(), signed)
        self.assertEqual(self.submissions, ["submit", "wait"])

    def test_resume_after_wait_stapling_and_signing_errors(self):
        for self.failure in ("wait", "staple", "sign"):
            with self.assertRaises(RuntimeError):
                self.prepare()
        self.failure = None
        self.prepare()
        first = (self.dist / NAME).read_bytes()
        self.prepare()
        self.assertEqual((self.dist / NAME).read_bytes(), first)
        self.assertEqual(self.submissions, ["submit", "wait", "wait"])
        self.assertEqual(sum(cmd[1] == "-c" for cmd in self.commands), 2)

    def test_unconfirmed_submit_does_not_repeat(self):
        self.failure = "submit"
        for _ in range(2):
            with self.assertRaises(RuntimeError):
                self.prepare()
        self.assertEqual(self.submissions, ["submit"])

    def test_rejection_stops_before_stapling(self):
        self.status = "Invalid"
        for _ in range(2):
            with self.assertRaises(RuntimeError):
                self.prepare()
        self.assertEqual(self.submissions, ["submit", "wait"])
        self.assertFalse(self.dist.exists())

    def test_tampered_archives_never_signed_or_resubmitted(self):
        self.prepare()
        for name in (NAME, "TheAgent.zip"):
            (self.work / "sparkle" / name).write_bytes(b"modified")
            with self.assertRaises(RuntimeError):
                self.prepare()
        self.assertEqual(self.submissions, ["submit", "wait"])


if __name__ == "__main__":
    unittest.main()
