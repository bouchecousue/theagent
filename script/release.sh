#!/bin/zsh
set -euo pipefail

release_script_dir="${0:A:h}"
project_dir="${release_script_dir:h}"
team_id="${TEAM_ID:-KG594VW54K}"
signing_identity="${SIGNING_IDENTITY:?Définir SIGNING_IDENTITY avec le certificat Developer ID Application}"
notary_profile="${NOTARY_PROFILE:-}"
notary_key="${NOTARY_KEY:-}"
notary_key_id="${NOTARY_KEY_ID:-}"
notary_issuer="${NOTARY_ISSUER:-}"
release_stamp="$(date -u +%Y%m%dT%H%M%SZ)"
release_dir="${project_dir}/.build/releases/${release_stamp}"
archive_path="${release_dir}/TheAgent.xcarchive"
app_path="${archive_path}/Products/Applications/TheAgent.app"
zip_path="${release_dir}/TheAgent-${release_stamp}.zip"

mkdir -p "${release_dir}"
cd "${project_dir}"

if ! security find-identity -v -p codesigning | grep -Fq "${signing_identity}"; then
    echo "Identité de signature introuvable : ${signing_identity}" >&2
    exit 1
fi

xcodegen generate
xcodebuild archive \
    -project TheAgent.xcodeproj \
    -scheme TheAgent \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -archivePath "${archive_path}" \
    DEVELOPMENT_TEAM="${team_id}" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="${signing_identity}" \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGNING_REQUIRED=YES \
    OTHER_CODE_SIGN_FLAGS="--timestamp"

# We package the xcarchive directly, without Xcode's export step. Sign the
# embedded Sparkle helpers first, then seal the framework and application.
framework="$app_path/Contents/Frameworks/Sparkle.framework"
sparkle="$framework/Versions/B"
sign_release_code() {
    /usr/bin/codesign --force --sign "$signing_identity" --timestamp --options runtime "$@"
}
sign_release_code "$sparkle/XPCServices/Installer.xpc"
sign_release_code --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
sign_release_code "$sparkle/Autoupdate"
sign_release_code "$sparkle/Updater.app"
sign_release_code "$framework"
sign_release_code --preserve-metadata=entitlements "$app_path"
for target in "$sparkle/XPCServices/Installer.xpc" "$sparkle/XPCServices/Downloader.xpc" \
              "$sparkle/Autoupdate" "$sparkle/Updater.app" "$framework" "$app_path"; do
    /usr/bin/codesign --verify --strict --all-architectures \
        "-R=anchor apple generic and certificate leaf[subject.OU] = \"$team_id\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$target"
    /usr/bin/codesign --display --verbose=4 "$target" 2>&1 | grep '^Timestamp='
done

codesign --verify --deep --strict --verbose=2 "${app_path}"
"${project_dir}/script/check_location_entitlement.sh" "${app_path}"
codesign --display --verbose=4 "${app_path}"
codesign --display --verbose=4 "${app_path}/Contents/MacOS/TheAgentTopologyDaemon"
ditto -c -k --sequesterRsrc --keepParent "${app_path}" "${zip_path}"

notary_auth=()
if [[ -n "${notary_profile}" ]]; then
    notary_auth=(--keychain-profile "${notary_profile}")
elif [[ -n "${notary_key}" && -n "${notary_key_id}" && -n "${notary_issuer}" ]]; then
    notary_auth=(--key "${notary_key}" --key-id "${notary_key_id}" --issuer "${notary_issuer}")
fi

if (( ${#notary_auth[@]} == 0 )); then
    echo "Archive Developer ID créée : ${zip_path}"
    echo "Notarisation non lancée : définir NOTARY_PROFILE ou NOTARY_KEY, NOTARY_KEY_ID et NOTARY_ISSUER."
    exit 0
fi

xcrun notarytool submit "${zip_path}" "${notary_auth[@]}" --wait
xcrun stapler staple "${app_path}"
xcrun stapler validate "${app_path}"
ditto -c -k --sequesterRsrc --keepParent "${app_path}" "${zip_path}.stapled"
mv "${zip_path}.stapled" "${zip_path}"
spctl --assess --type execute --verbose=4 "${app_path}"

echo "Archive Developer ID signée, notarisée et agrafée : ${zip_path}"
