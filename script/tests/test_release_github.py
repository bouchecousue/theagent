"""Offline GitHub transport tests. No credentials or live repository required."""

import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import release_github as github


VERSION = "1.0.11"
FILES = ["TheAgent-1.0.11.pkg", "TheAgent-1.0.11-Jamf.pkg", "LICENSE", "SHA256SUMS",
         "TheAgent-1.0.11.zip", "appcast.xml"]
FEED = "https://github.com/bouchecousue/theagent/releases/latest/download/appcast.xml"


class GitHubReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dist = Path(tmp.name)
        for name in FILES + ["private.log"]:
            (self.dist / name).write_bytes(name.encode())
        self.digests = {name: github.sha(self.dist / name) for name in FILES}
        self.assets = [dict(name=name, digest="sha256:" + digest, state="uploaded")
                       for name, digest in self.digests.items()]
        self.release = dict(id=14, tag_name="v1.0.11", name="TheAgent 1.0.11", body="notes",
                            target_commitish="main", draft=True, prerelease=False, assets=[])
        self.uploads = []

    def test_numeric_version_boundaries_and_path_validation(self):
        for version in ("1.0.9", "1.0.10"):
            self.assertEqual(github.names(version), [f"TheAgent-{version}.pkg",
                f"TheAgent-{version}-Jamf.pkg", "LICENSE", "SHA256SUMS"])
        self.assertEqual(github.names(VERSION), FILES)
        self.assertEqual(github.names("2.0.0")[-2:], ["TheAgent-2.0.0.zip", "appcast.xml"])
        with self.assertRaises(RuntimeError):
            github.names("../1.0.11")

    def api(self, endpoint, method="GET", data=None):
        if endpoint.startswith("/commits/"):
            return {"sha": "commit"}
        self.assertIn(endpoint, ("/releases/14", "/releases/latest"))
        if method == "PATCH":
            self.assertTrue(self.release["draft"])
            self.assertEqual(self.release["assets"], self.assets)
            self.assertEqual(data, {"draft": False, "make_latest": "true"})
            self.release.update(data)
        return self.release

    def upload(self, *args):
        path = Path(args[3])
        self.assertEqual(args, ("release", "upload", "v1.0.11", str(self.dist / path.name),
                                "--repo", github.REPO))
        self.uploads.append(path.name)
        self.release["assets"].append(self.assets[FILES.index(path.name)])

    def publish(self):
        with patch.object(github, "api", side_effect=self.api), patch.object(github, "gh", side_effect=self.upload):
            github.publish(VERSION, "commit", "notes", self.dist, 14, self.fail)

    def test_publish_six_files_and_resume_only_missing_assets(self):
        for already_uploaded in (0, 4, 5):
            with self.subTest(already_uploaded=already_uploaded):
                self.uploads.clear()
                self.release.update(draft=True, assets=self.assets[:already_uploaded])
                self.publish()
                self.publish()
                self.assertEqual(self.uploads, FILES[already_uploaded:])
                self.assertFalse(self.release["draft"])

    def test_mismatching_zip_or_feed_never_overwrites_or_publishes(self):
        for bad in (dict(self.assets[-2], digest="sha256:wrong"), dict(self.assets[-1], state="starter"),
                    dict(self.assets[-1], name="private.log"), self.assets[0]):
            with self.subTest(asset=bad):
                self.release.update(assets=self.assets[:4] + [bad])
                with self.assertRaises(RuntimeError):
                    self.publish()
                self.assertTrue(self.release["draft"])
                self.assertEqual(self.uploads, [])

    def test_public_download_checks_immutable_urls_and_all_six_digests(self):
        self.release.update(draft=False, assets=self.assets)
        urls = []
        folder = self.dist / "download"
        folder.mkdir()

        def request(args, **kwargs):
            urls.append(args[-1])
            target = Path(args[args.index("--output") + 1])
            if target.name == "release.json":
                target.write_text(json.dumps(self.release))
            else:
                target.write_bytes((self.dist / target.name).read_bytes())
            return subprocess.CompletedProcess(args, 0)

        with patch.object(github.subprocess, "run", side_effect=request):
            github.download(VERSION, folder, self.digests)
            self.assertEqual(urls[1:], [f"{github.URL}/releases/download/v{VERSION}/{name}" for name in FILES])
            (self.dist / "appcast.xml").write_bytes(b"old feed")
            with self.assertRaisesRegex(RuntimeError, "appcast.xml"):
                github.download(VERSION, folder, self.digests)

    def verify_feed(self, replies):
        urls = []

        def request(args, **kwargs):
            self.assertEqual(args[:2], ["curl", "-q"])
            self.assertIn("=https", args)
            urls.append(args[-1])
            reply = replies[min(len(urls) - 1, len(replies) - 1)]
            if reply is None:
                return subprocess.CompletedProcess(args, 22)
            Path(args[args.index("--output") + 1]).write_bytes(reply)
            return subprocess.CompletedProcess(args, 0)

        with patch.object(github.subprocess, "run", side_effect=request), patch.object(github.time, "sleep"):
            github.verify_latest_feed(VERSION, hashlib.sha256(b"current signed feed").hexdigest())
        return urls

    def test_latest_uses_plain_url_then_retries_stale_redirects_and_404(self):
        self.assertEqual(self.verify_feed([b"current signed feed"]), [FEED])
        urls = self.verify_feed([None, b"previous signed feed", b"current signed feed"])
        self.assertEqual(urls, [FEED] * 3)

    def test_latest_allows_for_delayed_cdn_propagation_on_the_actual_app_url(self):
        replies = [b"previous signed feed"] * 7 + [b"current signed feed"]
        self.assertEqual(self.verify_feed(replies), [FEED] * len(replies))

    def test_old_signed_bytes_do_not_pass_even_if_http_succeeds(self):
        with self.assertRaisesRegex(RuntimeError, "latest"):
            self.verify_feed([b"previous signed feed"])

    def test_no_latest_lookup_for_legacy_versions_or_invalid_reference(self):
        with patch.object(github.subprocess, "run") as request:
            github.verify_latest_feed("1.0.10", None)
            for value in (None, "", "wrong digest"):
                with self.assertRaises(RuntimeError):
                    github.verify_latest_feed(VERSION, value)
            request.assert_not_called()
