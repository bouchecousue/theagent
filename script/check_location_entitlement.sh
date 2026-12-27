#!/bin/zsh
# Test the signed product, not just the Xcode settings. locationd suppresses
# the prompt in hardened apps that omit the location entitlement.
set -euo pipefail
app="${1:?Indiquer le chemin de TheAgent.app}"
for key in NSLocationUsageDescription NSLocationWhenInUseUsageDescription; do
    if [[ -z "$(/usr/bin/plutil -extract "$key" raw -o - "$app/Contents/Info.plist")" ]]; then
        print -u2 "Description manquante dans Info.plist — $key"
        exit 1
    fi
done
if ! /usr/bin/codesign -d --entitlements - --xml "$app" 2>/dev/null |
    /usr/bin/xmllint --xpath 'boolean(/plist/dict/key[.="com.apple.security.personal-information.location"]/following-sibling::*[1][self::true])' - 2>/dev/null |
    /usr/bin/grep -qx true; then
    print -u2 "Signature de TheAgent sans droit de localisation. macOS bloquera la demande."
    exit 1
fi
print "TheAgent dispose du droit de localisation et de ses descriptions."
