"""Update release references in working copies. No Git or network operations."""
import re
from pathlib import Path
from typing import NamedTuple, Optional

BASE = "https://github.com/bouchecousue/theagent"
GUIDES = ("Jamf-Pro.md", "Jamf-Pro-EN.md")
READMES = ("README.md", "README.en.md")
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"
SHA = r"[0-9a-f]{64}"


class _Release(NamedTuple):
    version: str
    build: int
    sha: str


def _validate(version, build):
    if not isinstance(version, str) or not re.fullmatch(VERSION, version):
        raise RuntimeError("Version attendue au format X.Y.Z")
    if type(build) is not int or build < 1:
        raise RuntimeError("Le numéro de build doit être un entier positif")


def _read(path):
    if path.is_symlink() or not path.is_file():
        raise RuntimeError(f"Fichier absent ou lien symbolique : {path}")
    try:
        return path.read_bytes().decode("utf-8")
    except (OSError, UnicodeError) as exc:
        raise RuntimeError(f"Lecture impossible : {path}") from exc


def _current(path, text):
    # The French guide provides the baseline. All four files must agree with it.
    info = re.findall(rf"^Ce guide concerne \*\*TheAgent ({VERSION}), build ([1-9][0-9]*)\*\*", text, re.M)
    digest = re.findall(rf"^L’empreinte SHA-256 du paquet Jamf doit être `({SHA})`", text, re.M)
    if len(info) != 1 or len(digest) != 1:
        raise RuntimeError(f"Version, build ou empreinte absente ou ambiguë dans {path}")
    return _Release(info[0][0], int(info[0][1]), digest[0])


def _fields(name, release):
    """Only these specific portions of these lines belong to a release."""
    v, build, sha = release
    pkg = f"TheAgent-{v}"
    download = f"{BASE}/releases/download/v{v}/{pkg}"
    jamf = f"[{pkg}-Jamf.pkg]({download}-Jamf.pkg)"
    if name in READMES:
        return {"- **macOS ": (f"[{pkg}.pkg]({download}.pkg)", jamf)}

    fr = name == GUIDES[0]
    label = f"version {v}" if fr else f"{v} release page"
    policy = "Pilote" if fr else "Pilot"
    return {
        "Ce guide concerne " if fr else "This guide covers ": (f"**TheAgent {v}, build {build}**",),
        f"- [{pkg}-Jamf.pkg]": (jamf, f"[{label}]({BASE}/releases/tag/v{v})"),
        **{f"- [{profile}.mobileconfig]": (
            f"(https://raw.githubusercontent.com/bouchecousue/theagent/v{v}/deploy/mdm/{profile}.mobileconfig)",
        ) for profile in ("TheAgent-Managed-Login-Items", "TheAgent-Disable-Updates")},
        "Sparkle ": (f"[{pkg}.zip]({download}.zip)", f"[appcast.xml]({BASE}/releases/latest/download/appcast.xml)"),
        "pkg=TheAgent-": (f"pkg={pkg}-Jamf.pkg",),
        "L’empreinte SHA-256 du paquet Jamf" if fr else "The Jamf package’s SHA-256": (f"`{sha}`",),
        "2. Dans **Computers" if fr else "2. Go to **Computers": (f"**TheAgent {v} — {policy}**",),
        "En cas de mise à jour," if fr else "Before an update,": (
            f"({BASE}/blob/v{v}/Support/PackageScripts/postinstall)",
        ),
        "Contrôlez le reçu," if fr else "Check the package receipt,": (
            f"`{v}` puis `{build}`" if fr else f"`{v}` and `{build}`",
        ),
    }


def _update(path, text, before, after):
    lines = text.splitlines(keepends=True)
    fields = _fields(path.name, before)
    desired = _fields(path.name, after)
    for (prefix, old), new in zip(fields.items(), desired.values()):
        matches = [i for i, line in enumerate(lines) if line.startswith(prefix)]
        if len(matches) != 1:
            raise RuntimeError(f"Ligne absente ou ambiguë dans {path} : {prefix}")
        index = matches[0]
        for src, dst in zip(old, new):
            if lines[index].count(src) != 1:
                raise RuntimeError(f"Référence incohérente dans {path}, ligne {index + 1}")
            lines[index] = lines[index].replace(src, dst)
    return "".join(lines)


def _write(changes):
    # Validate the entire set before changing any file, including the second language.
    for path, (original, _) in changes.items():
        if _read(path) != original:
            raise RuntimeError(f"Modification concurrente de {path}")
    for path, (original, updated) in changes.items():
        if original != updated:
            try:
                path.write_bytes(updated.encode("utf-8"))
            except OSError as exc:
                raise RuntimeError(f"Écriture impossible : {path}") from exc
            if _read(path) != updated:
                raise RuntimeError(f"Relecture incorrecte de {path}")


def update_docs(root: Path, version: str, build: int, jamf_sha256: str) -> None:
    _validate(version, build)
    if not isinstance(jamf_sha256, str) or not re.fullmatch(SHA, jamf_sha256):
        raise RuntimeError("Empreinte SHA-256 du paquet Jamf invalide")
    target = _Release(version, build, jamf_sha256)
    paths = [root / "docs" / name for name in GUIDES] + [root / name for name in READMES]
    docs = {path: _read(path) for path in paths}
    current = _current(paths[0], docs[paths[0]])
    _write({path: (text, _update(path, text, current, target)) for path, text in docs.items()})


def _wiki_page(source, name, other):
    doc = _read(source / name)
    relative = f"]({other})"
    if doc.count(relative) != 1:
        raise RuntimeError(f"Sélecteur de langue absent ou ambigu dans {name}")
    return doc.replace(relative, f"]({BASE}/wiki/{Path(other).stem})")


def sync_wiki(root: Path, wiki: Path, previous_root: Optional[Path] = None) -> None:
    """For editorial changes, pass the previous tag's exact docs/ tree as baseline."""
    source = root / "docs"
    target = _current(source / GUIDES[0], _read(source / GUIDES[0]))
    current = _current(wiki / GUIDES[0], _read(wiki / GUIDES[0]))
    changes = {}
    divergent = []
    for name, other in zip(GUIDES, reversed(GUIDES)):
        path = wiki / name
        original = _read(path)
        updated = _wiki_page(source, name, other)
        expected = _update(path, updated, target, current)
        if previous_root is not None:
            expected = _wiki_page(previous_root / "docs", name, other)
        if original != expected:
            divergent.append(name)
        changes[path] = original, updated
    if divergent and any(old != new for old, new in changes.values()):
        raise RuntimeError(f"Le wiki diverge du dépôt. Vérifier {', '.join(divergent)} avant synchronisation.")
    _write(changes)


def notes(version: str, build: int) -> str:
    """Bilingual download instructions without an inferred changelog."""
    _validate(version, build)
    download = f"{BASE}/releases/download/v{version}"
    blob = f"{BASE}/blob/v{version}"
    app = f"{download}/TheAgent-{version}"
    return f"""## Français

**TheAgent {version}, build {build}** aide à comprendre pourquoi la connexion du Mac ralentit. Chez BoucheCousue, on pense que cet outil devrait pouvoir servir à tout le monde. On le partage gratuitement avec son code source.

- [Installer TheAgent sur un Mac]({app}.pkg) · [Voir la vidéo](https://youtu.be/Qlpx91kOHbI) · [Lire l’aide]({blob}/docs/Aide.md)
- [Télécharger le paquet Jamf]({app}-Jamf.pkg) · [Guide Jamf Pro]({BASE}/wiki/Jamf-Pro)
- [Archive de mise à jour Sparkle]({app}.zip) · [Flux de cette version]({download}/appcast.xml)

Choisissez un seul paquet. Avant une mise à jour, terminez toute capture d’incident en cours et quittez TheAgent.

## English

**TheAgent {version}, build {build}** helps explain why your Mac’s connection slows down. At BoucheCousue, we believe everyone should have access to this tool. We’re sharing it for free, including the source code.

- [Install TheAgent on one Mac]({app}.pkg) · [Watch the video](https://youtu.be/29pnYYUoj9M) · [Read the help guide]({blob}/docs/Help.md)
- [Download the Jamf package]({app}-Jamf.pkg) · [Jamf Pro guide]({BASE}/wiki/Jamf-Pro-EN)
- [Sparkle update archive]({app}.zip) · [Release feed]({download}/appcast.xml)

Choose one package. Before updating, finish any active incident capture and quit TheAgent.

[SHA-256]({download}/SHA256SUMS) · [Code source / Source code]({BASE}/archive/refs/tags/v{version}.zip) · [GNU GPLv3]({blob}/LICENSE)
"""
