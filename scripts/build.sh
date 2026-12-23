#!/bin/zsh
# Bygger og signerer build/Build/Products/Release/Referat.app
set -euo pipefail
cd "${0:A:h}/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
xcodegen generate --quiet
xcodebuild -project Referat.xcodeproj -scheme Referat -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build -packageAuthorizationProvider netrc -quiet build
codesign --verify --strict --verbose=1 build/Build/Products/Release/Referat.app
