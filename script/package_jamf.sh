#!/bin/zsh
set -euo pipefail

# The release orchestrator records the Apple submission ID before waiting.
sign_only=0
if [[ "${1:-}" == --sign-only ]]; then
    sign_only=1
    shift
fi
(( $# == 0 )) || { print -u2 "Usage: $0 [--sign-only]"; exit 2; }

script_dir="${0:A:h}"
project_dir="${script_dir:h}"

installer_identity="${INSTALLER_IDENTITY:-}"
notary_profile="${NOTARY_PROFILE:-}"
notary_key="${NOTARY_KEY:-}"
notary_key_id="${NOTARY_KEY_ID:-}"
notary_issuer="${NOTARY_ISSUER:-}"
app_path="${APP_PATH:-}"
package_version="${PACKAGE_VERSION:-}"
release_stamp="${RELEASE_STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
release_dir="${project_dir}/.build/releases/${release_stamp}"
package_scripts_dir="${project_dir}/Support/PackageScripts"

if [[ -z "${installer_identity}" ]]; then
    echo "INSTALLER_IDENTITY est requis (ex. Developer ID Installer: ... (KG594VW54K))." >&2
    echo "Lister les identités disponibles avec : security find-identity -v" >&2
    exit 2
fi

notary_auth=()
if [[ -n "${notary_profile}" ]]; then
    notary_auth=(--keychain-profile "${notary_profile}")
elif [[ -n "${notary_key}" && -n "${notary_key_id}" && -n "${notary_issuer}" ]]; then
    notary_auth=(--key "${notary_key}" --key-id "${notary_key_id}" --issuer "${notary_issuer}")
fi

if (( ! sign_only && ${#notary_auth[@]} == 0 )); then
    echo "Une authentification notarytool est requise pour produire un paquet de production." >&2
    echo "Définir NOTARY_PROFILE ou NOTARY_KEY, NOTARY_KEY_ID et NOTARY_ISSUER." >&2
    exit 2
fi

if [[ -z "${app_path}" ]]; then
    app_path="$({ find "${project_dir}/.build/releases" \
        -type d \
        -path '*/TheAgent.xcarchive/Products/Applications/TheAgent.app' \
        -prune \
        -print 2>/dev/null || true; } | sort | tail -n 1)"
fi

if [[ -z "${app_path}" || ! -d "${app_path}" ]]; then
    echo "Application TheAgent introuvable. Fournir APP_PATH=/chemin/vers/TheAgent.app." >&2
    exit 2
fi

if [[ -z "${package_version}" ]]; then
    package_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${app_path}/Contents/Info.plist")"
fi
package_path="${release_dir}/TheAgent-${package_version}.pkg"

helper_path="${app_path}/Contents/MacOS/TheAgentTopologyDaemon"
daemon_plist="${app_path}/Contents/Library/LaunchDaemons/fr.bouchecousue.theagent.topologyd.plist"
if [[ ! -x "${helper_path}" || ! -f "${daemon_plist}" ]]; then
    echo "Helper TheAgentTopologyDaemon ou plist SMAppService manquant dans l’application." >&2
    echo "Attendus : ${helper_path} et ${daemon_plist}" >&2
    exit 1
fi

if ! security find-identity -v | rg -Fq "${installer_identity}"; then
    echo "Identité Developer ID Installer introuvable : ${installer_identity}" >&2
    exit 1
fi

codesign --verify --deep --strict --verbose=2 "${app_path}"
"${project_dir}/script/check_location_entitlement.sh" "${app_path}"
codesign --verify --strict --verbose=2 "${helper_path}"
plutil -lint "${daemon_plist}" >/dev/null
mkdir -p "${release_dir}"

if [[ -e "${package_path}" ]]; then
    echo "Le paquet existe déjà : ${package_path}" >&2
    echo "Utiliser un autre RELEASE_STAMP ou déplacer l'artefact avant de recommencer." >&2
    exit 1
fi

if [[ ! -x "${package_scripts_dir}/postinstall" ]]; then
    echo "Script postinstall manquant ou non exécutable : ${package_scripts_dir}/postinstall" >&2
    exit 1
fi

pkgbuild \
    --component "${app_path}" \
    --scripts "${package_scripts_dir}" \
    --install-location /Applications \
    --identifier fr.bouchecousue.theagent.pkg \
    --version "${package_version}" \
    --sign "${installer_identity}" \
    "${package_path}"

pkgutil --check-signature "${package_path}"
if (( sign_only )); then
    print "Composant signé. Notarisation et agrafage à effectuer avant distribution."
    exit 0
fi
xcrun notarytool submit "${package_path}" \
    "${notary_auth[@]}" \
    --wait
xcrun stapler staple "${package_path}"
xcrun stapler validate "${package_path}"
spctl --assess --type install --verbose=4 "${package_path}"

echo "Paquet TheAgent signé, notarisé et agrafé : ${package_path}"
