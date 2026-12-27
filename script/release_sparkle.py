"""Prepare TheAgent's notarized application ZIP and signed Sparkle feed."""

import base64
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import tempfile
import uuid
import xml.etree.ElementTree as ET

import release_apple as apple


BUNDLE = "fr.bouchecousue.theagent"
NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DOWNLOAD = "https://github.com/bouchecousue/theagent/releases/download"


def _require(ok, message):
    if not ok:
        raise RuntimeError(message)


def _archive(app, target, env):
    apple._run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent",
                str(app), str(target)], env, "Archivage de TheAgent")


def _verify_code(app, env):
    requirement = (f'anchor apple generic and certificate leaf[subject.OU] = "{apple.TEAM}" '
                   'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    apple._run(["/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures",
                "-R=" + requirement, str(app)], env, "Signature Developer ID de TheAgent")


def stage_app(app: Path, work: Path) -> None:
    """Keep the original signed application and ZIP after the checkout is removed."""
    stage = work / "sparkle"
    _require(app.name == "TheAgent.app" and app.is_dir() and not app.is_symlink(),
             "Application signée introuvable.")
    if stage.exists():
        # A retry interrupted before the component was moved can build a new
        # timestamped signature. Never pair that build with a previous ZIP.
        for part in ("Contents/MacOS/TheAgent", "Contents/_CodeSignature/CodeResources"):
            _require(apple._sha(app / part) == apple._sha(stage / app.name / part),
                     "L’application Sparkle préparée diffère de la nouvelle archive.")
        return
    env = os.environ.copy()
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        folder = Path(tmp) / "sparkle"
        folder.mkdir()
        copy = folder / app.name
        apple._run(["/usr/bin/ditto", str(app), str(copy)], env, "Copie de TheAgent")
        _verify_code(copy, env)
        _archive(copy, folder / "TheAgent.zip", env)
        folder.rename(stage)


def _accept(archive, record, env):
    digest = apple._sha(archive)
    if record.exists():
        state = json.loads(record.read_bytes())
        _require(isinstance(state, dict) and digest == state.get("sha256_before"),
                 "L’archive Sparkle soumise à Apple a changé.")
        _require(state.get("id"), "Envoi du ZIP non confirmé. Vérifier l’historique Apple.")
        state["id"] = str(uuid.UUID(state["id"]))
    else:
        # A timeout before the receipt must never trigger a duplicate submission.
        apple._auth(env)
        state = {"sha256_before": digest, "status": "Submitting"}
        apple._save(record, state)
        submission, status = apple._notary("submit", archive, env)
        state.update(id=submission, status=status if status in ("Accepted", "Invalid", "Rejected")
                     else "Submitted")
        apple._save(record, state)
    if state["status"] in ("Submitting", "Submitted"):
        submission, status = apple._notary("wait", state["id"], env)
        _require(submission == state["id"] and status in ("Accepted", "Invalid", "Rejected"),
                 "Attente du ZIP non confirmée. Reprendre la préparation.")
        state["status"] = status
        apple._save(record, state)
    _require(state["status"] == "Accepted", "Notarisation du ZIP refusée par Apple.")
    return state


def _filename(version, build):
    _require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) and type(build) is int and build > 0,
             "Version Sparkle incorrecte.")
    return f"TheAgent-{version}.zip"


def _signer(env):
    _require(env.get("SPARKLE_BIN") and env.get("SPARKLE_ACCOUNT"),
             "Outils Sparkle ou compte de signature manquants.")
    return [str(Path(env["SPARKLE_BIN"]) / "sign_update"), "--account", env["SPARKLE_ACCOUNT"]]


def build_feed(dist: Path, version: str, build: int, env: dict, download_url=None) -> Path:
    """Sign both the ZIP enclosure and its XML feed. Tests can supply a loopback URL."""
    archive = dist / _filename(version, build)
    _require(archive.is_file() and not archive.is_symlink() and archive.stat().st_size,
             "ZIP Sparkle manquant.")
    signer = _signer(env)
    signature = apple._run([*signer, "-p", str(archive)], env, "Signature du ZIP Sparkle").strip()
    try:
        _require(len(base64.b64decode(signature, validate=True)) == 64, "Signature Sparkle invalide.")
    except ValueError:
        raise RuntimeError("Signature Sparkle invalide.") from None
    apple._run([*signer, "--verify", str(archive), signature], env, "Vérification du ZIP Sparkle")

    root = ET.Element("rss", {"version": "2.0", "xmlns:sparkle": NS})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "TheAgent"
    ET.SubElement(channel, "sparkle:bundleIdentifier").text = BUNDLE
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"TheAgent {version}"
    ET.SubElement(item, "sparkle:version").text = str(build)
    ET.SubElement(item, "sparkle:shortVersionString").text = version
    ET.SubElement(item, "sparkle:minimumSystemVersion").text = "14.0"
    ET.SubElement(item, "enclosure", {
        "url": download_url or f"{DOWNLOAD}/v{version}/{archive.name}",
        "length": str(archive.stat().st_size), "type": "application/octet-stream",
        "sparkle:edSignature": signature,
    })
    ET.indent(root)
    feed = dist / "appcast.xml"
    with tempfile.TemporaryDirectory(dir=dist) as tmp:
        staged = Path(tmp) / feed.name
        ET.ElementTree(root).write(staged, encoding="utf-8", xml_declaration=True)
        apple._run([*signer, str(staged), "--disable-signing-warning"], env, "Signature du flux Sparkle")
        apple._run([*signer, "--verify", str(staged)], env, "Vérification du flux Sparkle")
        staged.replace(feed)
    return feed


def _staple(archive, output, version, build, env, record, state):
    # Work on an extraction of the exact submitted ZIP, never on the PKG source.
    with tempfile.TemporaryDirectory(dir=archive.parent) as tmp:
        app = Path(tmp) / "TheAgent.app"
        apple._run(["/usr/bin/ditto", "-x", "-k", str(archive), tmp], env, "Extraction de TheAgent")
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        _require((info.get("CFBundleIdentifier"), info.get("CFBundleShortVersionString"),
                  info.get("CFBundleVersion")) == (BUNDLE, version, str(build)),
                 "Identifiant ou version de l’application Sparkle incorrects.")
        _verify_code(app, env)
        apple._run(["xcrun", "stapler", "staple", str(app)], env, "Agrafage de TheAgent")
        apple._run(["xcrun", "stapler", "validate", str(app)], env, "Ticket de TheAgent")
        apple._run(["/usr/sbin/spctl", "--assess", "--type", "execute", "--verbose=4", str(app)],
                   env, "Gatekeeper pour TheAgent")
        staged = Path(tmp) / output.name
        _archive(app, staged, env)
        state["sha256_after"] = apple._sha(staged)
        apple._save(record, state)
        staged.replace(output)


def prepare(work: Path, dist: Path, version: str, build: int, env: dict) -> None:
    """Resume the independent ZIP submission and publish only the stapled copy to dist."""
    _signer(env)
    stage = work / "sparkle"
    archive = stage / "TheAgent.zip"
    output = stage / _filename(version, build)
    _require(archive.is_file() and not archive.is_symlink(), "Archive Sparkle d’origine manquante.")
    records = work / "apple"
    records.mkdir(mode=0o700, exist_ok=True)
    record = records / "TheAgent.zip.json"
    with (records / "TheAgent.zip.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        _require(record.exists() or not output.exists(), "État de la notarisation du ZIP manquant.")
        state = _accept(archive, record, env)
        if not output.exists():
            _staple(archive, output, version, build, env, record, state)
        _require(not output.is_symlink() and apple._sha(output) == state.get("sha256_after"),
                 "Le ZIP agrafé ne correspond pas au fichier préparé.")
        dist.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=dist) as tmp:
            copy = Path(tmp) / output.name
            shutil.copyfile(output, copy)
            copy.replace(dist / output.name)
        build_feed(dist, version, build, env)
