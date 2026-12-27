"""Run pre-release tests on a disposable copy, never the distribution build."""

import os
import platform
import plistlib
import re
import shutil
import subprocess
import tempfile
from pathlib import Path


class _TestFailure(RuntimeError):
    """A safe, user-facing message."""


def run_tests(root: Path, workspace: Path) -> None:
    """Keep the original project untouched and all tool output under workspace."""
    step = "Préparation des tests"
    try:
        root = root.resolve(strict=True)
        workspace = workspace.resolve(strict=True)
        if workspace.is_relative_to(root):
            raise _TestFailure("Les tests nécessitent un dossier séparé du projet.")
        run = Path(tempfile.mkdtemp(prefix="tests-", dir=workspace))
        clone = run / "source"
        shutil.copytree(root, clone, ignore=shutil.ignore_patterns(
            ".git", ".build", "xcuserdata", "*.xcarchive"))
        # Only pass build essentials, never signing or publication credentials.
        env = {k: os.environ[k] for k in (
            "PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "DEVELOPER_DIR", "LANG"
        ) if k in os.environ}

        def execute(name, command, tests=True):
            log = run / (name + ".log")
            print(f"{step}…", flush=True)
            with log.open("xb") as out:
                log.chmod(0o600)
                subprocess.run(command, cwd=clone, env=env, stdin=subprocess.DEVNULL,
                               stdout=out, stderr=subprocess.STDOUT, check=True, timeout=1200)
            if tests:
                counts = re.findall(rb"(?m)^[ \t]*Executed (\d+) tests?\b", log.read_bytes())
                if not counts or not int(counts[-1]):
                    raise _TestFailure(f"{step} — aucun test exécuté.")
                print(f"{step} — {int(counts[-1])} tests réussis.", flush=True)

        step = "Tests de NetworkCheckKit"
        execute("kit", ["swift", "test", "--package-path", "Packages/NetworkCheckKit"])

        step = "Compilation de TheAgent pour les tests"
        project = clone / "TheAgent.xcodeproj" / "project.pbxproj"
        original = "PRODUCT_BUNDLE_IDENTIFIER = fr.bouchecousue.theagent"
        host = "fr.bouchecousue.theagent.releasetest"
        project.write_text(project.read_text().replace(original, "PRODUCT_BUNDLE_IDENTIFIER = " + host))
        destination = ["-destination", "platform=macOS,arch=" + platform.machine()]
        execute("build", [
            "xcodebuild", "-project", "TheAgent.xcodeproj", "-scheme", "TheAgent",
            "-configuration", "Debug", *destination, "-derivedDataPath", run / "debug",
            "CODE_SIGN_IDENTITY=-", "DEVELOPMENT_TEAM=", "CODE_SIGN_STYLE=Manual",
            "build-for-testing",
        ], tests=False)

        step = "Contrôle de l’isolation des tests"
        products = run / "debug/Build/Products"
        manifest, = products.glob("TheAgent*.xctestrun")
        plan = plistlib.loads(manifest.read_bytes())
        config, = plan["TestConfigurations"]
        target, = config["TestTargets"]
        app = products / "Debug/TheAgent.app"
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if (target["TestHostBundleIdentifier"] != host or info["CFBundleIdentifier"] != host
                or target["TestHostPath"] != "__TESTROOT__/Debug/TheAgent.app"
                or target["BlueprintName"] != "TheAgentTests"):
            raise _TestFailure("Hôte de test non isolé, lancement annulé.")

        for language, region in (("fr", "FR"), ("en", "GB")):
            step = f"Tests de TheAgent ({language.upper()})"
            home = run / ("home-" + language)
            (home / "Library").mkdir(parents=True)
            target["EnvironmentVariables"].update(HOME=str(home), CFFIXED_USER_HOME=str(home))
            # The dashboard starts monitoring only once onboarding has completed.
            target["CommandLineArguments"] = [
                "-hasCompletedPermissionOnboardingV1", "NO", "-ApplePersistenceIgnoreState", "YES",
                "-AppleLanguages", f"({language}-{region},{language})",
                "-AppleLocale", f"{language}_{region}",
            ]
            test_run = products / (language + ".xctestrun")
            test_run.write_bytes(plistlib.dumps(plan))
            execute(language, [
                "xcodebuild", "test-without-building", "-xctestrun", test_run, *destination,
                "-parallel-testing-enabled", "NO", "-resultBundlePath", run / (language + ".xcresult"),
            ])
    except _TestFailure:
        raise
    except subprocess.TimeoutExpired:
        raise _TestFailure(f"{step} — délai dépassé.") from None
    except Exception:
        raise _TestFailure(f"{step} — échec. Consulter les journaux privés.") from None
