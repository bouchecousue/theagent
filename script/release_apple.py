"""Apple signing and resumable notarization for the two TheAgent packages."""

import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import uuid
from xml.parsers.expat import ExpatError


TEAM = "KG594VW54K"
KEYS = ("NOTARY_KEY", "NOTARY_KEY_ID", "NOTARY_ISSUER")


def _run(args, env, action, timeout=120):
    # Never echo Apple's raw output or an exception containing the command line.
    try:
        result = subprocess.run(args, env=env, stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"{action} : délai dépassé.") from None
    except (OSError, ValueError, subprocess.SubprocessError):
        raise RuntimeError(f"{action} : commande indisponible.") from None
    if result.returncode:
        raise RuntimeError(f"{action} : échec (code {result.returncode}).")
    return result.stdout.decode("utf-8", errors="replace")


def _auth(env):
    key, key_id, issuer = (env.get(name) for name in KEYS)
    if key and key_id and issuer:
        return ["--key", key, "--key-id", key_id, "--issuer", issuer]
    if not any((key, key_id, issuer)) and env.get("NOTARY_PROFILE"):
        return ["--keychain-profile", env["NOTARY_PROFILE"]]
    raise RuntimeError("Authentification Apple absente ou incomplète.")


def _load_config(env):
    root = Path(env.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    config = root / "theagent" / "notary.plist"
    try:
        with config.open("rb") as stream:
            info = os.fstat(stream.fileno())
            if info.st_uid != os.getuid() or info.st_mode & 0o077:
                raise RuntimeError("Le fichier de configuration doit être privé (0600).")
            data = plistlib.load(stream)
            values = [data[k] for k in ("keyPath", "keyID", "issuerID")]
            if not all(isinstance(v, str) and v.strip() for v in values):
                raise ValueError
            env.update(zip(KEYS, values))
    except FileNotFoundError:
        return
    except (OSError, ValueError, TypeError, KeyError, ExpatError):
        raise RuntimeError("Configuration Apple illisible ou incomplète.") from None


def configure() -> dict:
    """Return a child environment. Explicit key > private plist > profile."""
    env = os.environ.copy()
    if not any(env.get(k) for k in KEYS):
        _load_config(env)
    auth = _auth(env)
    if env.get("NOTARY_KEY"):
        env.pop("NOTARY_PROFILE", None)
        key = Path(env["NOTARY_KEY"])
        try:
            readable = key.is_absolute() and key.is_file() and os.access(key, os.R_OK)
        except (OSError, ValueError):
            readable = False
        if not readable:
            raise RuntimeError("Clé Apple introuvable ou illisible.")

    env["TEAM_ID"] = TEAM
    identities = None
    for var, kind in (("SIGNING_IDENTITY", "Application"), ("INSTALLER_IDENTITY", "Installer")):
        if env.get(var):
            continue
        if identities is None:
            raw = _run(["security", "find-identity", "-v"], env, "Certificats Apple", 30)
            identities = re.findall(r'"([^"\n]+)"', raw)
        candidates = [s for s in identities if s.startswith(f"Developer ID {kind}: ")
                      and s.endswith(f"({TEAM})")]
        if len(candidates) != 1:
            raise RuntimeError(f"Certificat {kind} absent ou ambigu. Définir {var}.")
        env[var] = candidates[0]
    _run(["xcrun", "notarytool", "history", *auth, "--output-format", "json"],
         env, "Authentification Apple", 60)
    return env


def _sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _save(path, state):
    # A reader must see either the previous complete record or the new one.
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as tmp:
        json.dump(state, tmp, sort_keys=True)
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, path)


def _notary(action, target, env):
    raw = _run(["xcrun", "notarytool", action, str(target), *_auth(env),
                "--output-format", "json"], env, f"Apple {action}",
               3600 if action == "wait" else 600)
    try:
        reply = json.loads(raw)
        return str(uuid.UUID(reply["id"])), reply.get("status")
    except (ValueError, KeyError, AttributeError, TypeError):
        raise RuntimeError("Réponse de notarisation inexploitable.") from None


def _process(package, path, env):
    before = _sha(package)
    if path.exists():
        state = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(state, dict) or before not in (
                state.get("sha256_before"), state.get("sha256_after")):
            raise RuntimeError("Paquet différent du fichier soumis à Apple.")
        if not state.get("id"):
            raise RuntimeError("Envoi non confirmé. Vérifier l’historique Apple avant de reprendre.")
        state["id"] = str(uuid.UUID(state["id"]))
    else:
        _auth(env)
        # A failed connection may still have created a submission. Fail closed
        # if interrupted before Apple returns the ID, even on a later invocation.
        state = {"sha256_before": before, "status": "Submitting"}
        _save(path, state)
        submission, status = _notary("submit", package, env)
        if status not in ("Accepted", "Invalid", "Rejected"):
            status = "Submitted"
        state.update(id=submission, status=status)
        _save(path, state)
    if state["status"] in ("Submitted", "Submitting"):
        submission, status = _notary("wait", state["id"], env)
        if submission != state["id"] or status not in ("Accepted", "Invalid", "Rejected"):
            raise RuntimeError("Résultat Apple non confirmé. Reprendre l’attente.")
        state["status"] = status
        _save(path, state)
    if state["status"] != "Accepted":
        raise RuntimeError("Notarisation non acceptée. Consulter le journal Apple en privé.")

    if before != state.get("sha256_after"):
        # Staple a copy so a crash cannot leave an unknown digest in place.
        with tempfile.TemporaryDirectory(dir=package.parent) as tmp:
            staged = Path(tmp) / package.name
            shutil.copy2(package, staged)
            if _sha(staged) != state["sha256_before"]:
                raise RuntimeError("Paquet modifié pendant la notarisation.")
            _run(["xcrun", "stapler", "staple", str(staged)], env, "Agrafage Apple")
            if _sha(package) != before:
                raise RuntimeError("Paquet modifié pendant l’agrafage.")
            state["sha256_after"] = _sha(staged)
            _save(path, state)
            os.replace(staged, package)
    _run(["xcrun", "stapler", "validate", str(package)], env, "Ticket Apple")
    _run(["spctl", "--assess", "--type", "install", "--verbose=4", str(package)],
         env, "Gatekeeper")
    if _sha(package) != state["sha256_after"]:
        raise RuntimeError("Paquet modifié pendant les contrôles.")


def notarize(package: Path, state_dir: Path, env: dict) -> None:
    """Submit once per stable package name. Reuse state_dir for every retry."""
    try:
        if package.suffix != ".pkg" or not package.is_file() or package.is_symlink():
            raise RuntimeError("Paquet Apple introuvable ou incorrect.")
        state_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (state_dir / (package.name + ".lock")).open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            _process(package.absolute(), state_dir / (package.name + ".json"), env)
    except BlockingIOError:
        raise RuntimeError("Une autre notarisation est en cours pour ce paquet.") from None
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        raise RuntimeError("Paquet ou état de notarisation invalide.") from None
