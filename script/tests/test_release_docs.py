"""Release documentation tests run on disposable copies of the repository files."""
import plistlib
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "script"))
from release_docs import notes, sync_wiki, update_docs

FILES = ("README.md", "README.en.md", "docs/Jamf-Pro.md", "docs/Jamf-Pro-EN.md")
BASE = "https://github.com/bouchecousue/theagent"
TARGET = ("3.12.45", 402, "de" * 32)


class ReleaseDocsTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "docs").mkdir()
        self.wiki = self.root / "wiki"
        self.wiki.mkdir()
        for name in FILES:
            shutil.copyfile(ROOT / name, self.root / name)
        for name, other in [("Jamf-Pro", "Jamf-Pro-EN"), ("Jamf-Pro-EN", "Jamf-Pro")]:
            doc = (self.root / "docs" / (name + ".md")).read_text()
            page = doc.replace(f"]({other}.md)", f"]({BASE}/wiki/{other})")
            (self.wiki / (name + ".md")).write_text(page)
        guide = (self.root / FILES[2]).read_text()
        self.version, build = re.search(r"TheAgent ([0-9.]+), build ([0-9]+)", guide).groups()
        self.build = int(build)
        self.sha = re.search(r"Jamf doit être `([a-f0-9]{64})`", guide).group(1)

    def snapshot(self):
        return {file: file.read_bytes() for file in self.root.rglob("*.md")}

    def test_existing_release_and_wiki_are_unchanged(self):
        original = self.snapshot()
        update_docs(self.root, self.version, self.build, self.sha)
        sync_wiki(self.root, self.wiki)
        self.assertEqual(self.snapshot(), original)

    def test_update_restriction_is_a_separate_forced_boolean(self):
        mdm = ROOT / "deploy/mdm"
        profile = plistlib.loads((mdm / "TheAgent-Disable-Updates.mobileconfig").read_bytes())
        helper = plistlib.loads((mdm / "TheAgent-Managed-Login-Items.mobileconfig").read_bytes())
        self.assertEqual(profile["PayloadScope"], "System")
        self.assertEqual(profile["PayloadType"], "Configuration")
        payload, = profile["PayloadContent"]
        self.assertEqual(payload["PayloadType"], "com.apple.ManagedClient.preferences")
        for key in ("PayloadUUID", "PayloadIdentifier"):
            self.assertEqual(len({entry[key] for entry in (profile, payload, helper, *helper["PayloadContent"])}), 4)
        settings = payload["PayloadContent"]["fr.bouchecousue.theagent"]["Forced"]
        self.assertIs(settings[0]["mcx_preference_settings"]["DisableAppUpdates"], True)

    def test_update_only_release_references_and_sync_both_languages(self):
        history = f"\n## Archive\n\nTheAgent {self.version}, build {self.build}, `{self.sha}`.\n"
        for path in self.snapshot():
            with path.open("a") as out:
                out.write(history)
        (self.wiki / "Home.md").write_text("TheAgent")
        update_docs(self.root, *TARGET)
        sync_wiki(self.root, self.wiki)
        v, build, sha = TARGET
        for name in FILES:
            doc = (self.root / name).read_text()
            self.assertTrue(doc.endswith(history))
            self.assertIn(f"/download/v{v}/TheAgent-{v}-Jamf.pkg", doc)
            if name.startswith("README"):
                self.assertIn(f"/download/v{v}/TheAgent-{v}.pkg", doc)
                self.assertRegex(doc, r"(à partir de la|from) 1\.0\.8")
            else:
                self.assertIn(f"TheAgent {v}, build {build}", doc)
                self.assertIn(f"pkg=TheAgent-{v}-Jamf.pkg\n", doc)
                self.assertIn("1.0.11", doc)
                for profile in ("Managed-Login-Items", "Disable-Updates"):
                    self.assertIn(f"/v{v}/deploy/mdm/TheAgent-{profile}.mobileconfig)", doc)
                self.assertIn(f"/download/v{v}/TheAgent-{v}.zip)", doc)
                self.assertIn(f"{BASE}/releases/latest/download/appcast.xml", doc)
                self.assertIn(f"/blob/v{v}/Support/PackageScripts/postinstall", doc)
                self.assertIn(f"/releases/tag/v{v}", doc)
                self.assertIn(f"`{sha}`", doc)
                self.assertIn(f"`{build}`", doc)
                page = (self.wiki / Path(name).name).read_text()
                other = "Jamf-Pro" if "-EN" in name else "Jamf-Pro-EN"
                self.assertEqual(page, doc.replace(f"]({other}.md)", f"]({BASE}/wiki/{other})"))
        self.assertEqual((self.wiki / "Home.md").read_text(), "TheAgent")
        before = self.snapshot()
        update_docs(self.root, *TARGET)
        sync_wiki(self.root, self.wiki)
        self.assertEqual(self.snapshot(), before)

    def test_inconsistent_docs_fail_before_any_write(self):
        for name, old, bad in [
            (FILES[1], "/releases/download/", "/missing/"),
            (FILES[2], "pkg=TheAgent-", "pkg=Old-"),
            (FILES[2], "/TheAgent-Disable-Updates.mobileconfig", "/old.mobileconfig"),
            (FILES[3], "/latest/download/appcast.xml", "/missing.xml"),
            (FILES[2], f"/TheAgent-{self.version}.zip", "/old.zip"),
            (FILES[3], self.sha, "0" * 64),
            (FILES[3], f"and `{self.build}`", "and `99999`"),
            (FILES[3], "Before an update,", "Before an update,\nBefore an update,"),
        ]:
            with self.subTest(field=old):
                path = self.root / name
                original = path.read_text()
                self.assertIn(old, original)
                path.write_text(original.replace(old, bad))
                before = self.snapshot()
                with self.assertRaises(RuntimeError):
                    update_docs(self.root, *TARGET)
                self.assertEqual(self.snapshot(), before)
                path.write_text(original)

    def test_first_wiki_sync_requires_the_exact_previous_guides(self):
        previous = self.root / "previous"
        shutil.copytree(self.root / "docs", previous / "docs")
        for name in FILES[2:]:
            with (self.root / name).open("a") as out:
                out.write("\nNew editorial content.\n")
        update_docs(self.root, "1.0.11", 12, "0" * 64)
        with self.assertRaises(RuntimeError):
            sync_wiki(self.root, self.wiki)
        path = self.wiki / "Jamf-Pro-EN.md"
        page = path.read_text()
        for edited in (page + "\nManual edits\n", page.replace(self.sha, "ab" * 32)):
            path.write_text(edited)
            before = self.snapshot()
            with self.assertRaises(RuntimeError):
                sync_wiki(self.root, self.wiki, previous)
            self.assertEqual(self.snapshot(), before)
        path.write_text(page)
        sync_wiki(self.root, self.wiki, previous)
        sync_wiki(self.root, self.wiki, previous)
        for version, build in [("1.0.11", 12), ("1.0.12", 13)]:
            update_docs(self.root, version, build, "cd" * 32)
            sync_wiki(self.root, self.wiki)
            for name in FILES[2:]:
                page = (self.wiki / Path(name).name).read_text()
                self.assertIn(f"/v{version}/deploy/mdm/TheAgent-Disable-Updates.mobileconfig)", page)
                self.assertIn(f"/download/v{version}/TheAgent-{version}.zip)", page)
                self.assertIn("New editorial content.", page)

    def test_wiki_manual_change_or_missing_page_prevents_both_writes(self):
        update_docs(self.root, *TARGET)
        path = self.wiki / "Jamf-Pro-EN.md"
        path.write_text(path.read_text() + "\nManual edits\n")
        for missing in (False, True):
            if missing:
                path.unlink()
            before = self.snapshot()
            with self.assertRaises(RuntimeError):
                sync_wiki(self.root, self.wiki)
            self.assertEqual(self.snapshot(), before)

    def test_reject_invalid_inputs(self):
        original = self.snapshot()
        for version, build in [("v1.0.9", 10), ("1.0.9\n", 10), ("1.0.9", 0), ("1.0.9", True)]:
            with self.assertRaises(RuntimeError):
                notes(version, build)
            with self.assertRaises(RuntimeError):
                update_docs(self.root, version, build, self.sha)
        with self.assertRaises(RuntimeError):
            update_docs(self.root, self.version, self.build, "z" * 64)
        self.assertEqual(self.snapshot(), original)

    def test_generic_notes(self):
        version, build, _ = TARGET
        fr, en = notes(version, build).split("## English")
        self.assertIn("## Français", fr)
        for part, guide, video, suffix in [
            (fr, "Aide", "Qlpx91kOHbI", ""),
            (en, "Help", "29pnYYUoj9M", "-EN"),
        ]:
            self.assertIn(f"TheAgent {version}, build {build}", part)
            self.assertIn(f"https://youtu.be/{video}", part)
            self.assertIn(f"{BASE}/wiki/Jamf-Pro{suffix})", part)
            self.assertIn(f"{BASE}/blob/v{version}/docs/{guide}.md", part)
            for pkg in (f"TheAgent-{version}.pkg", f"TheAgent-{version}-Jamf.pkg", f"TheAgent-{version}.zip", "appcast.xml"):
                self.assertIn(f"{BASE}/releases/download/v{version}/{pkg}", part)
        self.assertIn(f"{BASE}/releases/download/v{version}/SHA256SUMS", en)


if __name__ == "__main__":
    unittest.main()
