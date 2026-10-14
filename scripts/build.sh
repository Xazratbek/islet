#!/bin/zsh
# Regenerates the Xcode project from project.yml, builds, and signs with the local
# "Islet Local Signing" identity so privacy grants survive rebuilds.
# usage: scripts/build.sh [Debug|Release] [--run] [--install]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-Debug}
IDENTITY="Islet Local Signing"
xcodegen generate --quiet
xcodebuild build \
  -project Islet.xcodeproj \
  -scheme Islet \
  -configuration "$CONFIG" \
  -destination "platform=macOS" \
  -derivedDataPath build \
  2>&1 | grep -E "error:|warning: .*/Islet/|BUILD (SUCCEEDED|FAILED)" || true
APP="build/Build/Products/$CONFIG/Islet.app"
[[ -d "$APP" ]] || exit 1
if security find-identity -p codesigning | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP/Contents/Resources/libMediaRemoteAdapter.dylib"
  codesign --force --sign "$IDENTITY" "$APP"
else
  echo "warning: '$IDENTITY' not found; app stays ad-hoc signed (privacy grants reset on rebuild)"
fi
if [[ " $* " == *" --install "* ]]; then
  pkill -x Islet || true
  rm -rf /Applications/Islet.app
  cp -R "$APP" /Applications/
  APP=/Applications/Islet.app
  echo "Installed to $APP"
fi
if [[ " $* " == *" --run "* || " $* " == *" --install "* ]]; then
  pkill -x Islet || true
  sleep 0.5
  open "$APP"
fi
