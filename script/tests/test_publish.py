"""Offline release rehearsal. Git pushes go only to disposable local bare repositories."""

from argparse import Namespace
from contextlib import ExitStack
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import publish as flow
import release_github as gh


class PublishTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        base = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.work = base / "work"
        self.work.mkdir()
        root = self.root = base / "local"
        root.mkdir()
        for name in (*flow.docs.READMES, "LICENSE", *("docs/" + f for f in flow.docs.GUIDES)):
            (root / name).parent.mkdir(exist_ok=True)
            shutil.copyfile(flow.ROOT / name, root / name)
        (root / "project.yml").write_text("  MARKETING_VERSION: 1.0.8\n  CURRENT_PROJECT_VERSION: 9\n")
        project = root / flow.PROJECT
        project.parent.mkdir()
        project.write_text("before\n")
        wiki = base / "wiki"
        wiki.mkdir()
        for name, other in zip(flow.docs.GUIDES, reversed(flow.docs.GUIDES)):
            (wiki / name).write_text((root / "docs" / name).read_text().replace(
                f"]({other})", f"]({gh.URL}/wiki/{Path(other).stem})"))

        stack.enter_context(patch.dict("os.environ", {
            "GIT_AUTHOR_NAME": "Test", "GIT_COMMITTER_NAME": "Test",
            "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_EMAIL": "test@example.invalid",
            "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
        }))
        stack.enter_context(patch.object(flow, "ROOT", root))
        stack.enter_context(patch.object(gh, "URL", str(base / "remote")))
        for src, remote in [(root, gh.URL), (wiki, gh.URL + ".wiki.git")]:
            flow.git("init", "-q", "-b", "main", cwd=src)
            flow.git("add", ".", cwd=src)
            flow.git("commit", "-qm", "start", cwd=src)
            flow.git("clone", "--bare", "-q", str(src), remote)
            flow.git("remote", "add", "origin", remote, cwd=src)

        self.args = Namespace(version="1.0.9", mode="publish", build=None, notes=None)
        self.release = None
        self.uploads = []
        self.fail_upload = None
        self.fail_creation = False
        self.stack = stack
        self.mock(flow.shutil, "which", return_value="tool")
        self.mock(flow, "command", side_effect=self.build)
        self.mock(flow, "component", side_effect=self.component)
        self.mock(flow.release_tests, "run_tests")
        self.mock(flow, "verify")
        self.mock(flow.apple, "configure", return_value={})
        self.mock(flow.apple, "notarize")
        self.mock(gh, "api", side_effect=self.api)
        self.mock(gh, "gh", side_effect=self.upload)
        self.mock(gh, "download")
        self.mock(gh, "verify_latest_feed")

    def mock(self, obj, name, **kwargs):
        return self.stack.enter_context(patch.object(obj, name, **kwargs))

    def api(self, endpoint="", method="GET", data=None):
        if not endpoint:
            return dict(full_name=gh.REPO, permissions={"push": True}, default_branch="main",
                        private=False, has_wiki=True)
        if endpoint.startswith("/releases?"):
            return [self.release] if self.release else []
        if endpoint.startswith("/commits/"):
            return {"sha": flow.git("rev-parse", endpoint.split("/")[-1] + "^{commit}")}
        if method == "POST":
            self.assertIsNone(self.release)
            self.release = dict(data, id=1, assets=[], prerelease=False)
            self.release["target_commitish"] = "main"
            if self.fail_creation:
                raise RuntimeError("Réponse perdue")
        if method == "PATCH":
            self.assertEqual(len(self.release["assets"]), 6 if self.args.version == "1.0.11" else 4)
            self.release.update(data)
        return self.release

    def upload(self, *args):
        self.assertEqual(args[:3], ("release", "upload", "v" + self.args.version))
        self.assertNotIn("--clobber", args)
        path = Path(args[3])
        if path.name == self.fail_upload:
            raise RuntimeError("interruption")
        self.uploads.append(path.name)
        self.release["assets"].append(dict(name=path.name, digest="sha256:" + gh.sha(path), state="uploaded"))

    def component(self, root, work, version, build, env, target):
        self.assertEqual(flow.project_version(root), (self.args.version, 10))
        target.write_bytes(b"component")
        if version == "1.0.11":
            (work / "sparkle").mkdir(exist_ok=True)
            (work / "sparkle/TheAgent.zip").write_bytes(b"unsigned fixture")

    def build(self, root, work, name, args, env):
        if name == "xcodegen":
            (root / flow.PROJECT).write_text("after\n")
        else:
            self.assertEqual(name, "installer")
            self.assertIn("--sign-only", args)
            (Path(args[-1]).parent / f"TheAgent-{self.args.version}-Installer.pkg").write_bytes(b"gui")

    def execute(self):
        with tempfile.TemporaryDirectory() as tmp:
            flow.run(self.args, self.work, Path(tmp))

    def test_check_and_prepare_never_publish(self):
        self.args.mode = "check"
        self.execute()
        flow.apple.notarize.assert_not_called()
        self.args.mode = "prepare"
        self.execute()
        self.assertIsNone(self.release)
        self.assertEqual(flow.git("tag", "--list"), "")
        self.assertEqual(flow.project_version(self.root), ("1.0.8", 9))
        self.assertEqual((self.work / "dist/TheAgent-1.0.9.pkg").read_bytes(), b"gui")
        self.assertEqual((self.work / "dist/TheAgent-1.0.9-Jamf.pkg").read_bytes(), b"component")

    def test_prepare_then_publish_sparkle_release(self):
        self.args.version = "1.0.11"
        self.args.mode = "prepare"
        files = ["TheAgent-1.0.11.pkg", "TheAgent-1.0.11-Jamf.pkg", "LICENSE", "SHA256SUMS",
                 "TheAgent-1.0.11.zip", "appcast.xml"]
        dist = self.work / "dist"
        env = {"SPARKLE_ACCOUNT": "offline-test"}
        self.mock(flow, "configure", return_value=env)

        def prepare_update(work, target, version, build, settings):
            self.assertEqual((work, target, version, build, settings), (self.work, dist, "1.0.11", 10, env))
            target.mkdir(exist_ok=True)
            (target / files[4]).write_bytes(b"stapled ZIP fixture")
            (target / files[5]).write_bytes(b"signed appcast fixture")

        sparkle = self.mock(flow.sparkle, "prepare", side_effect=prepare_update)
        self.execute()
        self.assertIsNone(self.release)
        self.assertEqual(flow.git("tag", "--list"), "")
        self.assertEqual(self.uploads, [])
        gh.download.assert_not_called()
        gh.verify_latest_feed.assert_not_called()
        self.assertEqual({p.name for p in dist.iterdir()}, set(files))
        digests = {name: gh.sha(dist / name) for name in files}
        sums = (dist / "SHA256SUMS").read_text().splitlines()
        self.assertCountEqual(sums, [f"{digests[name]}  {name}" for name in files[:2] + files[4:]])

        def check_latest(version, expected_sha):
            self.assertFalse(self.release["draft"])
            self.assertEqual(self.uploads, files)
            gh.download.assert_called_once()
            self.assertEqual(gh.download.call_args.args[0], version)
            self.assertEqual(gh.download.call_args.args[2], digests)

        gh.verify_latest_feed.side_effect = check_latest
        self.args.mode = "publish"
        self.execute()
        sparkle.assert_called_once()
        flow.component.assert_called_once()
        self.assertEqual(flow.apple.notarize.call_count, 2)
        gh.verify_latest_feed.assert_called_once_with("1.0.11", digests["appcast.xml"])
        self.assertEqual(flow.git("rev-parse", "v1.0.11^{commit}"), flow.git("rev-parse", "main"))
        self.assertEqual(flow.project_version(self.root), ("1.0.11", 10))
        self.assertEqual({name: gh.sha(dist / name) for name in files}, digests)

    def test_interruption_then_retry_and_repeat(self):
        self.fail_upload = "LICENSE"
        with self.assertRaisesRegex(RuntimeError, "interruption"):
            self.execute()
        self.assertTrue(self.release["draft"])
        self.fail_upload = None
        self.execute()
        self.execute()
        self.assertFalse(self.release["draft"])
        self.assertEqual(self.uploads, gh.names("1.0.9"))
        self.assertEqual(flow.apple.notarize.call_count, 2)
        self.assertEqual(flow.git("rev-parse", "v1.0.9^{commit}"), flow.git("rev-parse", "main"))
        self.assertEqual(flow.project_version(self.root), ("1.0.9", 10))
        self.assertEqual(flow.git("status", "--porcelain"), "")
        page = flow.git("show", "HEAD:Jamf-Pro.md", cwd=Path(gh.URL + ".wiki.git"))
        self.assertIn(gh.sha(self.work / "dist/TheAgent-1.0.9-Jamf.pkg"), page)

    def test_tampered_asset_stays_private(self):
        self.fail_upload = "LICENSE"
        with self.assertRaisesRegex(RuntimeError, "interruption"):
            self.execute()
        self.release["assets"][0]["digest"] = "sha256:wrong"
        with self.assertRaisesRegex(RuntimeError, "Empreinte"):
            self.execute()
        self.assertTrue(self.release["draft"])

    def test_recover_lost_create_response(self):
        self.fail_creation = True
        with self.assertRaisesRegex(RuntimeError, "Réponse perdue"):
            self.execute()
        self.assertTrue(self.release["draft"])
        self.execute()
        self.assertFalse(self.release["draft"])
        self.assertEqual(self.uploads, gh.names("1.0.9"))
        self.assertEqual(flow.apple.notarize.call_count, 2)

    def test_reject_modified_draft_after_lost_response(self):
        self.fail_creation = True
        with self.assertRaisesRegex(RuntimeError, "Réponse perdue"):
            self.execute()
        self.release["body"] = "Different description"
        with self.assertRaisesRegex(RuntimeError, "brouillon"):
            self.execute()
        self.assertTrue(self.release["draft"])
        self.assertEqual(self.uploads, [])

    def test_can_fix_sources_after_failed_tests(self):
        flow.release_tests.run_tests.side_effect = RuntimeError("Test failure")
        with self.assertRaisesRegex(RuntimeError, "Test failure"):
            self.execute()
        flow.apple.notarize.assert_not_called()
        flow.git("commit", "--allow-empty", "-qm", "fix")
        flow.git("push", "origin", "main")
        flow.release_tests.run_tests.side_effect = None
        self.execute()
        self.assertFalse(self.release["draft"])

    def test_wrong_version_or_existing_release_stops_before_signing(self):
        self.args.version = "1.0.8"
        with self.assertRaises(RuntimeError):
            self.execute()
        self.args.version = "1.0.9"
        self.release = dict(tag_name="v1.0.9", id=55)
        with self.assertRaises(RuntimeError):
            self.execute()
        flow.apple.configure.assert_not_called()

    def test_dirty_checkout(self):
        (self.root / "private.txt").write_text("never stage this")
        with self.assertRaisesRegex(RuntimeError, "propre"):
            self.execute()
        self.assertIsNone(self.release)

    def test_bad_version_arguments(self):
        for v in ("1.2", "v1.2.3", "1.2.03", "../1.0.8", "1.2.3;exit"):
            with self.assertRaises(RuntimeError):
                flow.version_tuple(v)
