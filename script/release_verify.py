"""Read-only checks on the signed macOS packages and Sparkle updates. No installation."""
import base64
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
RELEASES = "https://github.com/bouchecousue/theagent/releases"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
FRAMEWORK = Path("Contents/Frameworks/Sparkle.framework")
SIGNING_REQUIREMENT = (f'anchor apple generic and certificate leaf[subject.OU] = "{TEAM}" and '
                       'certificate leaf[field.1.2.840.113635.100.6.1.13] exists')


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
    if tuple(map(int, version.split("."))) >= (1, 0, 11):
        names.extend([f"TheAgent-{version}.zip", "appcast.xml"])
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
    component = target / "TheAgent.pkg" if (target / "TheAgent.pkg").is_dir() else target
    _check_tree(target, component / "Payload/TheAgent.app")


def _check_tree(folder, app):
    # Only the versioned links used by the bundled Sparkle framework are allowed.
    framework = app / FRAMEWORK
    links = {framework / name: "Versions/Current/" + name for name in (
        "Sparkle", "Resources", "Autoupdate", "Updater.app", "XPCServices",
        "Headers", "PrivateHeaders", "Modules")}
    links[framework / "Versions/Current"] = "B"
    for entry in folder.rglob("*"):
        if entry.is_symlink():
            _require(os.readlink(entry) == links.get(entry) and entry.exists(),
                     "Lien symbolique inattendu.")
        else:
            _require(entry.is_file() or entry.is_dir(), "Objet inattendu dans le paquet.")


def _tree(folder):
    # The graphical installer must embed the exact same component (including modes).
    def content(f):
        if f.is_symlink():
            return os.readlink(f)
        return hashlib.sha256(f.read_bytes()).digest() if f.is_file() else None

    return {f.relative_to(folder): (f.lstat().st_mode, content(f)) for f in folder.rglob("*")}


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


def _signed(target, binary):
    _require(set(_run("lipo", "-archs", binary).decode().split()) == ARCHES,
             "Binaire non universel.")
    _run("codesign", "--verify", "--deep", "--strict", "--all-architectures",
         "-R=" + SIGNING_REQUIREMENT, target)


def _code(target, binary, entitlements):
    _signed(target, binary)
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


def _sparkle_key(app, root):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    source = plistlib.loads((root / "Support/Info.plist").read_bytes())
    key = source["SUPublicEDKey"]
    _require(isinstance(key, str) and len(base64.b64decode(key, validate=True)) == 32,
             "Clé publique Sparkle invalide.")
    settings = {
        "SUFeedURL": RELEASES + "/latest/download/appcast.xml", "SUPublicEDKey": key,
        "SUVerifyUpdateBeforeExtraction": True, "SURequireSignedFeed": True,
        "SURequireFeedBundleIdentifier": True, "SUSignedFeedFailureExpirationInterval": 0,
        "SUAllowsKeyRotationBeforeExtraction": False, "SUAllowsPackageUpdates": False,
        "SUEnableAutomaticChecks": False, "SUAutomaticallyUpdate": False,
    }
    for plist in (source, info):
        for name, value in settings.items():
            _require(plist.get(name) == value and isinstance(plist[name], bool) == isinstance(value, bool),
                     "Configuration Sparkle incorrecte.")
    return key


def _framework(app):
    framework = app / FRAMEWORK
    info = plistlib.loads((framework / "Resources/Info.plist").read_bytes())
    _require(info["CFBundleIdentifier"] == "org.sparkle-project.Sparkle"
             and info["CFBundleShortVersionString"] == "2.11.1", "Version de Sparkle incorrecte.")
    _signed(framework, framework / "Sparkle")
    base = framework / "Versions/B"
    _signed(base / "Autoupdate", base / "Autoupdate")
    for path, binary in (("Updater.app", "Updater"), ("XPCServices/Downloader.xpc", "Downloader"),
                         ("XPCServices/Installer.xpc", "Installer")):
        _signed(base / path, base / path / "Contents/MacOS" / binary)
    for arch in ARCHES:
        deps = _run("otool", "-arch", arch, "-L", app / "Contents/MacOS/TheAgent")
        _require(b"/Sparkle.framework/Versions/B/Sparkle " in deps, "Sparkle non lié à l’application.")


# sign_update --verify needs the signing key. Public verification uses Apple's
# CryptoKit with only the key pinned by the source checkout. As in Sparkle's
# SPUExtractAppcastContent, the signed bytes end just before the final comment.
_VERIFY = """
import Foundation
import CryptoKit
let args = CommandLine.arguments
guard let raw = Data(base64Encoded: args[1]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
      let feed = try? Data(contentsOf: URL(fileURLWithPath: args[2])),
      let count = Int(args[3]), let signature = Data(base64Encoded: args[4]),
      key.isValidSignature(signature, for: feed.prefix(count)),
      let archive = try? Data(contentsOf: URL(fileURLWithPath: args[5])),
      let update = Data(base64Encoded: args[6]),
      key.isValidSignature(update, for: archive) else { exit(1) }
"""


def _feed(feed, archive, key, version, build):
    content, marker, trailer = feed.read_bytes().rpartition(b"<!-- sparkle-signatures:\n")
    match = re.fullmatch(rb"edSignature: ([A-Za-z0-9+/]{86}==)\nlength: ([0-9]+)\n-->\n?", trailer)
    _require(marker and marker not in content and match and int(match[2]) == len(content),
             "Signature du flux Sparkle absente ou incorrecte.")
    rss = ET.fromstring(content)
    channel, = rss.findall("channel")
    item, = channel.findall("item")
    enclosure, = item.findall("enclosure")
    _require(rss.tag == "rss" and rss.get("version") == "2.0"
             and [e.text for e in channel.findall(SPARKLE + "bundleIdentifier")] == [APP],
             "Identifiant du flux Sparkle incorrect.")
    for name, expected in (("version", str(build)), ("shortVersionString", version),
                           ("minimumSystemVersion", "14.0")):
        _require([e.text for e in item.findall(SPARKLE + name)] == [expected],
                 "Version du flux Sparkle incorrecte.")
    signature = enclosure.get(SPARKLE + "edSignature", "")
    _require(re.fullmatch(r"[A-Za-z0-9+/]{86}==", signature) and enclosure.attrib == {
        "url": f"{RELEASES}/download/v{version}/TheAgent-{version}.zip",
        "type": "application/octet-stream", "length": str(archive.stat().st_size),
        SPARKLE + "edSignature": signature}, "Archive du flux Sparkle incorrecte.")
    _run("xcrun", "swift", "-e", _VERIFY, key, feed, str(len(content)), match[1].decode(),
         archive, signature)


def _update(app, archive, feed, target, root, version, build):
    key = _sparkle_key(app, root)
    _framework(app)
    _feed(feed, archive, key, version, build)
    _run("ditto", "-x", "-k", archive, target)
    _only(target, "TheAgent.app")
    update = target / "TheAgent.app"
    _check_tree(target, update)
    _run("xcrun", "stapler", "validate", update)
    assessment = _run("spctl", "--assess", "--type", "execute", "--verbose=4", update, stderr=True)
    _require(b"source=Notarized Developer ID" in assessment.splitlines(), "Notarisation non confirmée.")
    _application(update, root, version, build)
    packaged, zipped = _tree(app), _tree(update)
    # The detached ticket can be stapled after building the installer package.
    for tree in (packaged, zipped):
        tree.pop(Path("Contents/CodeResources"), None)
    _require(packaged == zipped, "Applications différentes dans le ZIP et le paquet.")


def verify(dist: Path, root: Path, version: str, build: int) -> None:
    """Verify final release artifacts against the checked-out sources, without running them."""
    try:
        graphical, jamf, *sparkle = _check_files(dist, root, version)
        with tempfile.TemporaryDirectory() as work:
            ui, component = Path(work) / "installer", Path(work) / "component"
            _expand(graphical, ui)
            _expand(jamf, component)
            _installer(ui, root, version, build)
            _require(_tree(ui / "TheAgent.pkg") == _tree(component), "Les composants diffèrent.")
            app = _component(component, root, version, build)
            _application(app, root, version, build)
            if sparkle:
                _update(app, *sparkle, Path(work) / "update", root, version, build)
    except (OSError, ValueError, LookupError, TypeError, ET.ParseError,
            ExpatError, plistlib.InvalidFileException, subprocess.SubprocessError):
        raise RuntimeError("Impossible de vérifier les fichiers de distribution.") from None
