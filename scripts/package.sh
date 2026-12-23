#!/bin/zsh
# Lager dist/Referat.zip til en annen Mac.
set -euo pipefail
cd "${0:A:h}/.."
scripts/build.sh
mkdir -p dist
ditto -c -k --keepParent build/Build/Products/Release/Referat.app dist/Referat.zip
echo "$PWD/dist/Referat.zip"
