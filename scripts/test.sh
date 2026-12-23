#!/bin/zsh
# Release-bygg: resamplingen er mye tregere uten optimalisering.
set -euo pipefail
cd "${0:A:h}/../ReferatCore"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
swift test --disable-keychain -c release -Xswiftc -enable-testing "$@"
