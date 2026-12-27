#!/bin/zsh
# Wrap the existing Jamf component without rebuilding the app or its scripts.
set -euo pipefail

project_dir="${0:A:h:h}"
artwork="$project_dir/Support/Installer"
sign_only=0
if [[ "${1:-}" == --sign-only ]]; then
    sign_only=1
    shift
fi
if (( $# != 1 )) || [[ ! -f "$1" ]]; then
    print -u2 "Usage: $0 [--sign-only] /chemin/vers/TheAgent-VERSION.pkg"
    exit 2
fi
input="${1:A}"
: "${INSTALLER_IDENTITY:?Définir INSTALLER_IDENTITY}"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    auth=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${NOTARY_KEY:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER:-}" ]]; then
    auth=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
elif (( ! sign_only )); then
    print -u2 "Définir NOTARY_PROFILE ou les trois variables de clé API de package_jamf.sh."
    exit 2
fi

stage="$(mktemp -d "${input:h}/.installer.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/packages"
component="$stage/packages/TheAgent.pkg"
cp "$input" "$component"
pkgutil --check-signature "$component" > "$stage/signature.txt"
grep -Eq 'Developer ID Installer: .*\(KG594VW54K\)' "$stage/signature.txt" || {
    print -u2 "Le paquet doit être signé par l’équipe TheAgent."
    exit 1
}
xcrun stapler validate "$component"
pkgutil --expand "$component" "$stage/check"
info="$stage/check/PackageInfo"
if [[ ! -f "$info" ]] || [[ "$(xmllint --xpath 'string(/pkg-info/@identifier)' "$info")" != fr.bouchecousue.theagent.pkg ]]; then
    print -u2 "Le paquet source doit être un composant Jamf TheAgent."
    exit 1
fi
version="$(xmllint --xpath 'string(/pkg-info/@version)' "$info")"
if [[ ! "$version" =~ '^[0-9]+([.][0-9]+)*$' ]] ||
   [[ "$version" != "$(xmllint --xpath 'string(/pkg-info/bundle[@id="fr.bouchecousue.theagent"]/@CFBundleShortVersionString)' "$info")" ]]; then
    print -u2 "Versions du composant et de l’application invalides ou différentes."
    exit 1
fi
output="${input:h}/TheAgent-$version-Installer.pkg"
if [[ -e "$output" ]]; then
    print -u2 "Un installateur existe déjà dans ce répertoire."
    exit 1
fi

cp -R "$artwork/Resources" "$stage/Resources"
xcrun swift "$artwork/DrawBrand.swift" "$stage/Resources" \
    "$project_dir/Sources/Assets.xcassets/AppIcon.appiconset/TheAgent-AppIcon-256.png" "$version"
sed "s/__VERSION__/$version/g" "$artwork/Distribution.xml" > "$stage/Distribution.xml"
product="$stage/${output:t}"
productbuild --distribution "$stage/Distribution.xml" --resources "$stage/Resources" \
    --package-path "$stage/packages" --sign "$INSTALLER_IDENTITY" "$product"

pkgutil --check-signature "$product"
/usr/sbin/installer -showChoicesXML -pkg "$product" -target / > /dev/null
if (( sign_only )); then
    ln "$product" "$output"
    print "Installateur signé. Notarisation et agrafage à effectuer avant distribution."
    exit 0
fi
xcrun notarytool submit "$product" "${auth[@]}" --wait
xcrun stapler staple "$product"
xcrun stapler validate "$product"
spctl --assess --type install --verbose=4 "$product"
# Link into the same directory only once all checks have succeeded.
ln "$product" "$output"
shasum -a 256 "$output"
