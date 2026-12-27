"""Read-only checks on the two signed macOS release packages. No installation."""
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from xml.parsers.expat import ExpatError

TEAM = "KG594VW54K"
APP = "fr.bouchecousue.theagent"
ARCHES = {"arm64", "x86_64"}


def _require(ok, message):
    if not ok:
        raise RuntimeError(message)


def _run(tool, *args, stderr=False):
    # Never relay Apple diagnostics: they may contain identities and local paths.
    folder = "/usr/sbin/" if tool in ("pkgutil", "spctl") else "/usr/bin/"
    result = subprocess.run([folder + tool, *args], capture_output=True, timeout=120,
                            env={"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C",
                                 **{k: os.environ[k] for k in ("HOME", "DEVELOPER_DIR") if k in os.environ}})
    _require(result.returncode == 0, f"Contrôle macOS refusé ({tool}).")
    return result.stderr if stderr else result.stdout


def _check_files(dist, root, version):
    _require(re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version), "Version invalide.")
    names = [f"TheAgent-{version}.pkg", f"TheAgent-{version}-Jamf.pkg"]
    for name in [*names, "LICENSE", "SHA256SUMS"]:
        file = dist / name
        _require(file.is_file() and not file.is_symlink() and file.stat().st_size,
                 "Fichier de distribution absent ou invalide.")
    _require((dist / "LICENSE").read_bytes() == (root / "LICENSE").read_bytes(),
             "Licence différente du dépôt.")
    expected = [hashlib.sha256((dist / n).read_bytes()).hexdigest() + "  " + n for n in names]
    _require(sorted((dist / "SHA256SUMS").read_text("ascii").splitlines()) == sorted(expected),
             "Empreintes des paquets incorrectes.")
    return [dist / n for n in names]


def _expand(package, target):
    signature = _run("pkgutil", "--check-signature", package).decode()
    _require(re.search(rf"(?m)^\s*1\. Developer ID Installer: .+ \({TEAM}\) *$", signature),
             "Signature de l’installateur inattendue.")
    _run("xcrun", "stapler", "validate", package)
    assessment = _run("spctl", "--assess", "--type", "install", "--verbose=4", package, stderr=True)
    _require(b"source=Notarized Developer ID" in assessment.splitlines(), "Notarisation non confirmée.")
    _run("pkgutil", "--expand-full", package, target)
    _require(all(not p.is_symlink() and (p.is_file() or p.is_dir()) for p in target.rglob("*")),
             "Objet inattendu dans le paquet.")


def _tree(folder):
    # The graphical installer must embed the exact same component (including modes).
    return {f.relative_to(folder): (f.stat().st_mode, hashlib.sha256(f.read_bytes()).digest()
                                   if f.is_file() else None) for f in folder.rglob("*")}


def _only(folder, *names):
    _require({p.name for p in folder.iterdir()} == set(names), "Contenu du paquet inattendu.")


def _bundle(node, version, build):
    _require(node is not None and node.get("id") == APP
             and node.get("CFBundleShortVersionString") == version
             and node.get("CFBundleVersion") == str(build), "Version du bundle incorrecte.")


def _installer(folder, root, version, build):
    _only(folder, "Distribution", "Resources", "TheAgent.pkg")
    doc = ET.parse(folder / "Distribution")
    refs = doc.findall("pkg-ref[@version]")
    _require(len(refs) == 1 and refs[0].get("version") == version
             and refs[0].get("id") == APP + ".pkg" and refs[0].text == "#TheAgent.pkg",
             "Composant graphique incorrect.")
    _bundle(doc.find("pkg-ref/bundle-version/bundle"), version, build)
    resources = folder / "Resources"
    _only(resources, "fr.lproj", "en.lproj", "Brand.png", "BrandDark.png")
    for image in ("Brand.png", "BrandDark.png"):
        _require((resources / image).read_bytes().startswith(b"\x89PNG\r\n\x1a\n"),
                 "Illustration de l’installateur invalide.")
    for lang in ("fr.lproj", "en.lproj"):
        _only(resources / lang, "Welcome.html", "Conclusion.html")
        for page in (resources / lang).iterdir():
            source = root / "Support/Installer/Resources" / lang / page.name
            _require(page.read_bytes() == source.read_bytes(), "Textes de l’installateur différents.")


def _component(folder, root, version, build):
    _only(folder, "Bom", "PackageInfo", "Scripts", "Payload")
    _only(folder / "Scripts", "postinstall")
    _only(folder / "Payload", "TheAgent.app")
    info = ET.parse(folder / "PackageInfo").getroot()
    _require(info.get("identifier") == APP + ".pkg" and info.get("version") == version
             and info.get("install-location") == "/Applications" and info.get("relocatable") == "false",
             "Métadonnées du paquet incorrectes.")
    _bundle(info.find("bundle"), version, build)
    script = folder / "Scripts/postinstall"
    _require(info.find("scripts/postinstall[@file='./postinstall']") is not None
             and os.access(script, os.X_OK)
             and script.read_bytes() == (root / "Support/PackageScripts/postinstall").read_bytes(),
             "Script de fin d’installation incorrect.")
    return folder / "Payload/TheAgent.app"


def _code(target, binary, entitlements):
    _require(set(_run("lipo", "-archs", binary).decode().split()) == ARCHES,
             "Binaire non universel.")
    # Apple Developer ID Application certificate, constrained to our signing team.
    requirement = (f'anchor apple generic and certificate leaf[subject.OU] = "{TEAM}" and '
                   'certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    _run("codesign", "--verify", "--deep", "--strict", "--all-architectures",
         "-R=" + requirement, target)
    for arch in ARCHES:
        details = _run("codesign", "-d", "--verbose=4", "--arch", arch, target, stderr=True)
        _require(b"(runtime)" in details, "Protection d’exécution absente.")
        xml = _run("codesign", "-d", "--arch", arch, "--entitlements", "-", "--xml", target)
        _require(plistlib.loads(xml) == entitlements, "Droits de signature incorrects.")


def _application(app, root, version, build):
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    _require(info["CFBundleIdentifier"] == APP and info["CFBundleExecutable"] == "TheAgent"
             and info["CFBundleShortVersionString"] == version and info["CFBundleVersion"] == str(build),
             "Application ou build incorrect.")
    _require(info["NSLocationUsageDescription"] and info["NSLocationWhenInUseUsageDescription"],
             "Descriptions de localisation absentes.")
    binaries = contents / "MacOS"
    _only(binaries, "TheAgent", "TheAgentTopologyDaemon")
    rights = plistlib.loads((root / "Support/TheAgent.entitlements").read_bytes())
    _require(rights.get("com.apple.security.personal-information.location") is True,
             "Droit de localisation absent.")
    _code(app, binaries / "TheAgent", rights)
    helper = binaries / "TheAgentTopologyDaemon"
    _code(helper, helper, {"com.apple.application-identifier": TEAM + "." + APP + ".topologyd"})
    daemon = Path("LaunchDaemons") / (APP + ".topologyd.plist")
    _require((contents / "Library" / daemon).read_bytes() == (root / "Support" / daemon).read_bytes(),
             "Déclaration du service incorrecte.")
    resources = contents / "Resources"
    _require((resources / "IEEEOUI.tsv").read_bytes() == (root / "Resources/IEEEOUI.tsv").read_bytes(),
             "Base des constructeurs différente.")
    for lang in ("fr.lproj", "en.lproj"):
        tables = ["Localizable.strings", "InfoPlist.strings", "Help.strings"]
        if (root / "Resources" / lang / "Report.strings").exists():
            tables.append("Report.strings")
        for name in tables:
            strings = Path(lang) / name
            expected = _run("plutil", "-convert", "xml1", "-o", "-", root / "Resources" / strings)
            actual = _run("plutil", "-convert", "xml1", "-o", "-", resources / strings)
            _require(plistlib.loads(expected) == plistlib.loads(actual), "Traductions différentes.")


def verify(dist: Path, root: Path, version: str, build: int) -> None:
    """Verify final release artifacts against the checked-out sources, without running them."""
    try:
        graphical, jamf = _check_files(dist, root, version)
        with tempfile.TemporaryDirectory() as work:
            ui, component = Path(work) / "installer", Path(work) / "component"
            _expand(graphical, ui)
            _expand(jamf, component)
            _installer(ui, root, version, build)
            _require(_tree(ui / "TheAgent.pkg") == _tree(component), "Les composants diffèrent.")
            _application(_component(component, root, version, build), root, version, build)
    except (OSError, ValueError, LookupError, TypeError, ET.ParseError,
            ExpatError, plistlib.InvalidFileException, subprocess.SubprocessError):
        raise RuntimeError("Impossible de vérifier les fichiers de distribution.") from None
