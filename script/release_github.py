"""GitHub release transport. Only the version-specific allowlist may leave dist/."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

REPO = "bouchecousue/theagent"
URL = "https://github.com/" + REPO


def names(version):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise RuntimeError("Version de publication invalide.")
    files = [f"TheAgent-{version}.pkg", f"TheAgent-{version}-Jamf.pkg", "LICENSE", "SHA256SUMS"]
    if tuple(map(int, version.split("."))) >= (1, 0, 11):
        files.extend([f"TheAgent-{version}.zip", "appcast.xml"])
    return files


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def gh(*args, data=None):
    cmd = ["gh", *args]
    p = subprocess.run(cmd, input=data, capture_output=True, timeout=300,
                       env={**os.environ, "GH_HOST": "github.com", "GH_PROMPT_DISABLED": "1"})
    if p.returncode:
        # Never echo HTTP headers or credential helper output.
        raise RuntimeError(f"GitHub ({args[0]}) a échoué. Vérifier la connexion et les droits de gh.")
    return p.stdout


def api(endpoint="", method="GET", data=None):
    args = ["api", f"repos/{REPO}{endpoint}", "--method", method]
    if data is not None:
        return json.loads(gh(*args, "--input", "-", data=json.dumps(data).encode()))
    return json.loads(gh(*args))


def find(tag):
    # The list includes private drafts for users with push access, unlike the public tag endpoint.
    page = 1
    while True:
        batch = api(f"/releases?per_page=100&page={page}")
        for release in batch:
            if release["tag_name"] == tag:
                return release
        if len(batch) < 100:
            return None
        page += 1


def preflight(tag, saved_id, pending=False):
    repo = api()
    if (repo["full_name"].lower() != REPO or repo["default_branch"] != "main"
            or repo["private"] or not repo["permissions"]["push"] or not repo["has_wiki"]):
        raise RuntimeError("Vérifier le dépôt public, main, le wiki et les droits de publication.")
    current = find(tag)
    if current and pending and not saved_id and current.get("draft") and not current["assets"]:
        # A connection loss may have hidden the response to our POST. The caller
        # must also match the title, notes and pushed commit before any upload.
        return current
    if (current and current["id"] != saved_id) or (saved_id and not current):
        raise RuntimeError(f"État GitHub inattendu pour {tag}. Aucun remplacement automatique.")
    return current


def asset_map(release):
    by_name = {asset["name"]: asset for asset in release["assets"]}
    if len(by_name) != len(release["assets"]):
        raise RuntimeError("Pièces jointes en double sur GitHub.")
    return by_name


def compare(release, expected, *, allow_missing=False):
    found = asset_map(release)
    if set(found) - set(expected):
        raise RuntimeError("Pièces jointes inattendues. Vérifier la release sur GitHub.")
    for name, asset in found.items():
        if asset["state"] != "uploaded" or asset.get("digest") != "sha256:" + expected[name]:
            raise RuntimeError(f"Empreinte ou état GitHub incorrect pour {name}. Aucun écrasement.")
    if not allow_missing and set(found) != set(expected):
        raise RuntimeError("La release est incomplète.")
    return [name for name in expected if name not in found]


def publish(version, commit, body, dist, release_id, remember):
    tag = "v" + version
    expected = {name: sha(dist / name) for name in names(version)}
    if not release_id:
        if find(tag):
            raise RuntimeError(f"Une release existe déjà pour {tag}.")
        remember(None)
        release = api("/releases", "POST", {"tag_name": tag, "name": f"TheAgent {version}",
                      "body": body, "target_commitish": commit, "draft": True})
        release_id = release["id"]
        remember(release_id)

    endpoint = f"/releases/{release_id}"

    def read():
        obj = api(endpoint)
        if (obj["id"] != release_id or obj["tag_name"] != tag or obj["prerelease"]
                or obj["name"] != f"TheAgent {version}"
                or obj["target_commitish"] not in (commit, "main")
                or (obj["body"] or "").splitlines() != body.splitlines()):
            raise RuntimeError("La destination ou les notes ont changé. Vérifier le brouillon.")
        return obj

    release = read()
    # GitHub can return "main" as target_commitish for an existing tag.
    if api("/commits/" + tag)["sha"] != commit:
        raise RuntimeError("Le tag ne pointe plus vers le commit validé.")
    if release["draft"]:
        print(f"Vérification des pièces jointes du brouillon {tag}…")
        for name in compare(release, expected, allow_missing=True):
            gh("release", "upload", tag, str(dist / name), "--repo", REPO)
        release = read()
        compare(release, expected)
        if api("/commits/" + tag)["sha"] != commit or api("/commits/main")["sha"] != commit:
            raise RuntimeError("Le tag ou main a changé. Le brouillon reste privé.")
        if release["draft"]:
            api(endpoint, "PATCH", {"draft": False, "make_latest": "true"})
    final = read()
    compare(final, expected)
    if final["draft"] or api("/releases/latest")["id"] != release_id:
        raise RuntimeError("GitHub ne confirme pas la publication comme dernière version.")


def _public_get(url, path, *, expected_sha=None):
    """Use public links without cookies, token or gh credentials."""
    # GitHub can cache the latest redirect for a few minutes. A cache-busting
    # query can already return the new feed while installed apps see the old one.
    # Require the exact URL bundled in TheAgent on every attempt.
    delays = (0, 2, 5, 10, 20, 30, 45, 60, 90, 90) if expected_sha else (0, 2, 5, 10, 20)
    for delay in delays:
        if delay:
            if expected_sha:
                print(f"Flux latest en attente. Prochain contrôle dans {delay} s.", flush=True)
            time.sleep(delay)
        p = subprocess.run(["curl", "-q", "--fail", "--silent", "--location", "--proto", "=https",
                            "--retry", "3", "--max-time", "120", "--output", str(path), url],
                           timeout=520, capture_output=True)
        if p.returncode == 0:
            if expected_sha is None or sha(path) == expected_sha:
                return
        elif p.returncode != 22 and expected_sha is None:
            break  # Only retry HTTP errors on immutable tag URLs.
    if expected_sha is not None:
        raise RuntimeError("Le flux public latest ne confirme pas l’appcast de la version publiée.")
    raise RuntimeError(f"Téléchargement public impossible pour {path.name}.")


def verify_latest_feed(version, expected_sha):
    """Compare the public Sparkle URL with the verified bytes of this tag."""
    if "appcast.xml" not in names(version):
        return
    if not isinstance(expected_sha, str) or not re.fullmatch(r"[a-f0-9]{64}", expected_sha):
        raise RuntimeError("Empreinte de référence de l’appcast invalide.")
    with tempfile.TemporaryDirectory() as tmp:
        _public_get(f"{URL}/releases/latest/download/appcast.xml", Path(tmp) / "appcast.xml",
                    expected_sha=expected_sha)


def download(version, folder, expected=None):
    files = names(version)
    tag = "v" + version
    with tempfile.TemporaryDirectory() as tmp:
        meta = Path(tmp) / "release.json"
        _public_get(f"https://api.github.com/repos/{REPO}/releases/tags/{tag}", meta)
        obj = json.loads(meta.read_bytes())
    if obj["tag_name"] != tag or obj["draft"] or obj["prerelease"]:
        raise RuntimeError(f"{tag} indisponible en version publique.")
    for name in files:
        _public_get(f"{URL}/releases/download/{tag}/{name}", folder / name)
    actual = {name: sha(folder / name) for name in files}
    compare(obj, actual)
    if expected is not None and actual != expected:
        raise RuntimeError("Les fichiers téléchargés diffèrent des originaux validés.")
