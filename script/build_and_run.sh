#!/bin/zsh
set -euo pipefail

SCRIPT_DIR=${0:A:h}
PROJECT_DIR=${SCRIPT_DIR:h}
DERIVED_DIR="$PROJECT_DIR/.build/DerivedData"

cd "$PROJECT_DIR"

# Keep the local run deterministic when an installed or another DerivedData
# copy is already active under the same process name.
/usr/bin/pkill -u "$(/usr/bin/id -u)" -x TheAgent >/dev/null 2>&1 || true
for _ in {1..30}; do
  /usr/bin/pgrep -u "$(/usr/bin/id -u)" -x TheAgent >/dev/null 2>&1 || break
  /bin/sleep 0.1
done

xcodegen generate
xcodebuild \
  -project TheAgent.xcodeproj \
  -scheme TheAgent \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED_DIR" \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual \
  build

APP_PATH="$DERIVED_DIR/Build/Products/Debug/TheAgent.app"
open "$APP_PATH"
print "$APP_PATH"
