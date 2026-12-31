#!/bin/zsh
# Legger ut dist/<versjon> på GitHub, slik scripts/release.sh laget den. Brukere med appen får tilbud om versjonen etterpå.
set -euo pipefail
cd "${0:A:h}/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
REPO=bjornhellem/referat
SPARKLE=build-release/SourcePackages/artifacts/sparkle/Sparkle/bin
fail() { echo "$1" >&2; exit 1 }
VERSION=${1:?Bruk: scripts/publish.sh <versjon>}
DIR=dist/$VERSION
DMG=$DIR/Referat-$VERSION.dmg
COMMIT=$(<$DIR/commit)

[[ $COMMIT == $(git rev-parse HEAD) && -z $(git status --porcelain -- . ':!ReferatCore/Package.resolved') ]] || fail "DMG-en er ikke bygget fra gjeldende commit. Kjør scripts/release.sh på nytt."
git fetch --quiet origin
[[ $COMMIT == $(git rev-parse origin/main) ]] || fail "Commiten er ikke pushet til origin/main."
xcrun stapler validate -q $DMG
$SPARKLE/sign_update --account referat --verify $DIR/appcast.xml
signature=$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' $DIR/appcast.xml | head -1)
$SPARKLE/sign_update --account referat --verify $DMG $signature

# Kladd først: versjonslisten blir ikke synlig før alle filene er på plass.
gh release create v$VERSION -R $REPO --draft --target $COMMIT --title "Referat $VERSION" --notes-file utgaver/$VERSION.md $DMG $DIR/appcast.xml
gh release edit v$VERSION -R $REPO --draft=false --latest
