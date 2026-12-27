#!/usr/bin/env python3
"""Build a TheAgent release on the signing Mac. No network writes without an explicit mode."""

import argparse
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

import release_apple as apple
import release_docs as docs
import release_github as github
import release_tests
from release_verify import verify

ROOT = Path(__file__).resolve().parents[1]
PROJECT = "TheAgent.xcodeproj/project.pbxproj"
RELEASE_FILES = ("project.yml", PROJECT, *docs.READMES, *("docs/" + f for f in docs.GUIDES))
VERSION = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def git(*args, cwd=None):
    p = subprocess.run(["git", *args], cwd=cwd or ROOT, capture_output=True, text=True,
                       timeout=180, env={**os.environ, "GIT_TERMINAL_PROMPT": "0"})
    require(p.returncode == 0, f"Échec de git {args[0]}. Vérifier la branche et les droits d’accès.")
    return p.stdout.strip()


def clean():
    require(git("branch", "--show-current") == "main" and not git("status", "--porcelain"),
            "Utiliser une branche main propre, avec les changements déjà commités et poussés.")
    for kind in ([], ["--push"]):
        urls = git("remote", "get-url", *kind, "--all", "origin").lower().splitlines()
        require(len(urls) == 1 and urls[0].removesuffix(".git") in
                (github.URL.lower(), "git@github.com:" + github.REPO, "ssh://git@github.com/" + github.REPO),
                "Le dépôt origin doit être celui de TheAgent sur GitHub.")
    return git("rev-parse", "HEAD")


def version_tuple(version):
    require(re.fullmatch(VERSION, version), "Utiliser une version X.Y.Z, par exemple 1.0.9.")
    return tuple(map(int, version.split(".")))


def project_version(root):
    text = (root / "project.yml").read_text()
    versions = re.findall(r"^ +MARKETING_VERSION: (\S+)$", text, re.M)
    builds = re.findall(r"^ +CURRENT_PROJECT_VERSION: ([0-9]+)$", text, re.M)
    require(len(versions) == len(builds) == 1, "Version ou build ambigu dans project.yml.")
    version_tuple(versions[0])
    return versions[0], int(builds[0])


def command(source, work, name, args, env):
    # The build tools may print the signing identity and paths. Keep them private.
    with (work / (name + ".log")).open("wb") as stream:
        os.fchmod(stream.fileno(), 0o600)
        p = subprocess.run(args, cwd=source, env=env, stdin=subprocess.DEVNULL,
                           stdout=stream, stderr=subprocess.STDOUT, timeout=1800)
    require(p.returncode == 0, f"Échec de {name}. Consulter le journal privé {name}.log.")


def build_env(env):
    # Do not let release.sh submit a third artifact (the ZIP).
    return {k: v for k, v in env.items() if not k.startswith(("NOTARY_", "GH_", "GITHUB_"))
            and k not in ("PACKAGE_VERSION", "RELEASE_STAMP", "APP_PATH")}


def set_version(source, work, version, build):
    path = source / "project.yml"
    text = path.read_text()
    for key, value in (("MARKETING_VERSION", version), ("CURRENT_PROJECT_VERSION", build)):
        text, count = re.subn(rf"^( +{key}: )\S+$", rf"\g<1>{value}", text, flags=re.M)
        require(count == 1, "Format de project.yml inattendu.")
    path.write_text(text)
    require(project_version(source) == (version, build), "Échec de la mise à jour de la version.")
    command(source, work, "xcodegen", ["xcodegen", "generate"], build_env(os.environ))


@contextmanager
def checkout(parent, revision):
    # Build exactly the committed tree, never stray files from the developer's checkout.
    source = parent / "source"
    git("worktree", "add", "--quiet", "--detach", str(source), revision)
    try:
        yield source
    finally:
        git("worktree", "remove", "--force", str(source))


def component(source, work, version, build, env, target):
    print("Compilation universelle et signature Developer ID…", flush=True)
    env = build_env(env)
    command(source, work, "archive", ["./script/release.sh"], env)
    archives = list((source / ".build/releases").glob("*/TheAgent.xcarchive"))
    require(len(archives) == 1, "Archive absente ou ambiguë.")
    app = archives[0] / "Products/Applications/TheAgent.app"
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require((info["CFBundleShortVersionString"], info["CFBundleVersion"]) == (version, str(build)),
            "Version ou build incorrect dans l’application signée.")
    env.update(APP_PATH=str(app), RELEASE_STAMP=archives[0].parent.name)
    command(source, work, "jamf", ["./script/package_jamf.sh", "--sign-only"], env)
    os.replace(archives[0].parent / target.name, target)


def prepare(source, work, version, build, env):
    stage, dist = work / "packages", work / "dist"
    stage.mkdir(exist_ok=True)
    app_name, jamf_name, _, _ = github.names(version)
    jamf, gui = stage / app_name, stage / f"TheAgent-{version}-Installer.pkg"
    if not jamf.exists():
        require(not gui.exists() and not (work / "apple").exists(), "Composant d’origine manquant.")
        release_tests.run_tests(source, work)
        component(source, work, version, build, env, jamf)
    print("Notarisation et contrôle du composant Jamf…", flush=True)
    apple.notarize(jamf, work / "apple", env)
    if not gui.exists():
        require(not (work / "apple" / (gui.name + ".json")).exists(), "Installateur d’origine manquant.")
        command(source, work, "installer",
                ["./script/package_installer.sh", "--sign-only", str(jamf)], build_env(env))
    print("Notarisation et contrôle de l’installateur graphique…", flush=True)
    apple.notarize(gui, work / "apple", env)

    # Rename in a separate directory: the graphical download takes the component's old name.
    dist.mkdir(exist_ok=True)
    for src, name in [(gui, app_name), (jamf, jamf_name), (source / "LICENSE", "LICENSE")]:
        shutil.copyfile(src, dist / name)
    (dist / "SHA256SUMS").write_text("".join(
        f"{github.sha(dist / name)}  {name}\n" for name in (app_name, jamf_name)))
    verify(dist, source, version, build)
    return {name: github.sha(dist / name) for name in github.names(version)}


def remote(tag):
    rows = git("ls-remote", "origin", "refs/heads/main", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}")
    refs = {ref: sha for sha, ref in (line.split() for line in rows.splitlines())}
    return refs["refs/heads/main"], refs.get(f"refs/tags/{tag}", ""), refs.get(f"refs/tags/{tag}^{{}}", "")


def check_git(tag, base, commit):
    require(clean() in (base, commit), "Les sources ont changé depuis le début de la préparation.")
    main, tagged, peeled = remote(tag)
    local = git("tag", "--list", tag)
    if local:
        require(commit and git("rev-parse", tag + "^{commit}") == commit, "Tag local déjà utilisé.")
    if tagged:
        require(commit and main == peeled == commit and local and git("rev-parse", tag) == tagged,
                "Tag distant déjà utilisé ou modifié.")
    else:
        require(main == base, "main a avancé sur GitHub. Synchroniser le dépôt avant de continuer.")
    return bool(tagged)


def push_sources(source, tag, base, commit, save):
    if not commit:
        require(not check_git(tag, base, None), "Ce tag existe déjà.")
        git("add", "--", *RELEASE_FILES, cwd=source)
        changes = set(git("diff", "--cached", "--name-only", cwd=source).splitlines())
        require(changes <= set(RELEASE_FILES), "Fichiers inattendus dans le commit de version.")
        git("diff", "--cached", "--check", cwd=source)
        if changes:
            git("commit", "-qm", "TheAgent " + tag, "--", *RELEASE_FILES, cwd=source)
        commit = git("rev-parse", "HEAD", cwd=source)
        save(commit=commit)
    if not check_git(tag, base, commit):
        if not git("tag", "--list", tag):
            git("tag", "-a", tag, commit, "-m", "TheAgent " + tag)
        git("push", "--atomic", "origin", commit + ":refs/heads/main", "refs/tags/" + tag)
    require(check_git(tag, base, commit), "Envoi du tag non confirmé.")
    if git("rev-parse", "HEAD") != commit:
        git("merge", "--ff-only", commit)
    return commit


def postcheck(source, temp, version, build, expected=None):
    print("Vérification des téléchargements publics…", flush=True)
    download = temp / "download"
    download.mkdir()
    github.download(version, download, expected)
    verify(download, source, version, build)


def update_wiki(wiki, tag):
    if git("status", "--porcelain", cwd=wiki):
        git("add", "--", *docs.GUIDES, cwd=wiki)
        git("commit", "-qm", "Jamf Pro · TheAgent " + tag, "--", *docs.GUIDES, cwd=wiki)
        git("push", "origin", "HEAD", cwd=wiki)
    require(git("ls-remote", "origin", "HEAD", cwd=wiki).split()[0] == git("rev-parse", "HEAD", cwd=wiki),
            "Mise à jour du wiki non confirmée.")

def run(args, work, temp):
    version = args.version
    tag = "v" + version
    if args.mode == "verify":
        # Read the matching sources even when the checkout has moved on.
        with checkout(temp, "refs/tags/" + tag) as source:
            current, number = project_version(source)
            require(current == version, "Le tag ne correspond pas au projet.")
            postcheck(source, temp, version, number)
        return

    tools = ("git", "gh", "curl", "xcodegen", "xcodebuild", "swift", "xcrun", "security", "codesign",
             "pkgbuild", "productbuild", "pkgutil", "rg", "spctl", "xmllint")
    for tool in tools:
        require(shutil.which(tool), f"Outil requis introuvable — {tool}.")
    state_path = work / "state.json"
    state = json.loads(state_path.read_bytes()) if state_path.exists() else {}

    def save(**fields):
        state.update(fields)
        staged = work / "state.tmp"
        staged.write_text(json.dumps(state, indent=2, sort_keys=True) + "\n")
        staged.replace(state_path)

    # A failed test or build may require a fix on main. Bind to the original
    # sources permanently as soon as the first package has been staged.
    if (state and set(state) <= {"base", "version", "build", "body"}
            and not (work / "apple").exists() and not any((work / "packages").glob("*.pkg"))
            and clean() != state.get("base")):
        state.clear()
    base = state.get("base") or clean()
    commit = state.get("commit")
    pushed = check_git(tag, base, commit)
    pending = pushed and state.get("draft_pending", False)
    release = github.preflight(tag, state.get("release_id"), pending)
    with checkout(temp, base) as source:
        previous, prev_build = project_version(source)
        require(version_tuple(version) > version_tuple(previous),
                f"Choisir une version supérieure à {previous}. Utiliser --verify pour un tag existant.")
        build = state.get("build", args.build if args.build is not None else prev_build + 1)
        require(build > prev_build and args.build in (None, build), "Numéro de build incohérent.")
        require(state.get("version", version) == version, "État local d’une autre version.")
        print(f"TheAgent {version} · build {build} · {args.mode}", flush=True)

        body = docs.notes(version, build)
        if args.notes:
            custom = args.notes.read_text().strip()
            require(custom and len(custom) < 10000 and "PRIVATE KEY" not in custom,
                    "Notes de version vides ou incorrectes.")
            body = custom + "\n\n" + body
        elif "body" in state:
            body = state["body"]
        require(body == state.get("body", body) or not (state.get("release_id") or pending),
                "Les notes du brouillon ont changé.")

        wiki = temp / "wiki"
        git("clone", "--quiet", "--depth=1", github.URL + ".wiki.git", str(wiki))
        set_version(source, work, version, build)
        # Exercise the documentation update before any costly submission.
        docs.update_docs(source, version, build, "0" * 64)
        docs.sync_wiki(source, wiki)
        if args.mode == "check":
            apple.configure()
            print("Accès Apple, certificats, dépôt et guides vérifiés. Aucune soumission.")
            return

        dist = work / "dist"
        save(base=base, build=build, version=version, body=body)
        if "artifacts" not in state:
            expected = prepare(source, work, version, build, apple.configure())
            save(artifacts=expected)
        else:
            expected = state["artifacts"]
            require(expected == {p: github.sha(dist / p) for p in github.names(version)},
                    "Les fichiers préparés ont changé.")
            verify(dist, source, version, build)
        docs.update_docs(source, version, build, expected[github.names(version)[1]])
        docs.sync_wiki(source, wiki)
        if args.mode == "prepare":
            print(f"Paquets contrôlés dans .build/publish/{tag}/dist/. Aucune publication GitHub.")
            return

        print("Envoi du commit de version et du tag…", flush=True)
        commit = push_sources(source, tag, base, commit, save)
        if pending and release:
            require(release["name"] == f"TheAgent {version}" and
                    (release["body"] or "").splitlines() == body.splitlines() and
                    release["target_commitish"] in (commit, "main") and not release["prerelease"],
                    "Le brouillon existant ne correspond pas à la tentative de création.")
            save(release_id=release["id"], draft_pending=False)
        github.publish(version, commit, body, dist, state.get("release_id"),
                       lambda value: save(release_id=value, draft_pending=value is None))
        postcheck(source, temp, version, build, expected)
        update_wiki(wiki, tag)
        print(f"Publication et wiki vérifiés — {github.URL}/releases/tag/{tag}")


def main():
    parser = argparse.ArgumentParser(description="Préparer, publier ou contrôler une version de TheAgent.")
    parser.add_argument("version", help="numéro X.Y.Z sans le préfixe v")
    mode = parser.add_mutually_exclusive_group()
    for flag, help_text in [
        ("check", "vérifier les prérequis sans soumettre ni publier (par défaut)"),
        ("prepare", "compiler, tester, signer et notariser chez Apple, sans publier"),
        ("publish", "préparer, publier sur GitHub puis vérifier les téléchargements et le wiki"),
        ("verify", "télécharger et vérifier une version publique avec son tag local"),
    ]:
        mode.add_argument("--" + flag, dest="mode", action="store_const", const=flag, help=help_text)
    parser.set_defaults(mode="check")
    parser.add_argument("--build", type=int, help="numéro de build (par défaut, précédent + 1)")
    parser.add_argument("--notes", type=Path, help="texte Markdown public à ajouter avant les liens bilingues")
    args = parser.parse_args()
    version_tuple(args.version)
    if args.mode == "verify" and (args.build is not None or args.notes):
        parser.error("--verify utilise uniquement le tag local et la version publique.")
    area = ROOT / ".build/publish"
    area.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (area / "publish.lock").open("a") as lock, tempfile.TemporaryDirectory() as tmp:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("Une publication est déjà en cours.") from None
        work = area / ("v" + args.version)
        work.mkdir(mode=0o700, exist_ok=True)
        run(args, work, Path(tmp))
        if args.mode == "verify":
            print(f"{args.version} — les deux paquets publics sont valides.")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit("Interruption. Relancer la même commande pour reprendre.")
    except RuntimeError as exc:
        sys.exit(f"Arrêt — {exc}")
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
        sys.exit(f"Arrêt — {type(exc).__name__}. Vérifier les fichiers, la connexion et les journaux privés.")
