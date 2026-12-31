#!/bin/zsh
# Bygger, signerer (Developer ID) og notariserer dist/<versjon>/Referat-<versjon>.dmg, og lager den signerte versjonslisten appcast.xml.
#   scripts/release.sh                      lager filene, publiserer ingenting. Prøv dem, og kjør så scripts/publish.sh
#   scripts/release.sh --uten-notarisering  stopper etter signering og kontroll
# Øk MARKETING_VERSION og CURRENT_PROJECT_VERSION i project.yml først, og skriv utgaver/<versjon>.md.
# Krever Apple-innlogging i nøkkelringen (xcrun notarytool store-credentials <navn> --team-id T2CZ3GSEG5),
# med navnet i NOTARY_PROFILE, og Sparkle-nøkkelen «referat» i nøkkelringen. Den må aldri i git.
set -euo pipefail
cd "${0:A:h}/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
MODE=${1:-}
[[ -z $MODE || $MODE == --uten-notarisering ]] || { echo "Ukjent valg: $MODE"; exit 1 }
PROFILE=${NOTARY_PROFILE:-referat-notary}
IDENTITY=DBA8A664BB04DFE6CF581E4A2212F67D69DF2006   # Developer ID Application
TEAM=T2CZ3GSEG5
REPO=bjornhellem/referat
FEED=https://github.com/$REPO/releases/latest/download/appcast.xml
OUT=build-release
APP=$OUT/Build/Products/Release/Referat.app
SPARKLE=$OUT/SourcePackages/artifacts/sparkle/Sparkle/bin
fail() { echo "$1" >&2; exit 1 }

COMMIT=$(git rev-parse HEAD)
[[ -z $(git status --porcelain -- . ':!ReferatCore/Package.resolved') ]] || COMMIT=ucommittet

xcodegen generate --quiet
# Egen mappe, så det daglige bygget beholder sitt sertifikat og dermed tillatelsene.
xcodebuild -project Referat.xcodeproj -scheme Referat -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath $OUT -packageAuthorizationProvider netrc -quiet \
  CODE_SIGN_IDENTITY=$IDENTITY OTHER_CODE_SIGN_FLAGS=--timestamp REFERAT_FEED=$FEED clean build

VERSION=$(plutil -extract CFBundleShortVersionString raw $APP/Contents/Info.plist)
BUILD=$(plutil -extract CFBundleVersion raw $APP/Contents/Info.plist)
NOTES=utgaver/$VERSION.md
[[ -f $NOTES ]] || fail "$NOTES mangler"

# Xcode signerer bare rammeverket ytterst, så Sparkles hjelpeprogrammer signeres her, innenfra og ut.
# XPC-tjenestene trengs bare i sandkasse.
FW=$APP/Contents/Frameworks/Sparkle.framework
rm -rf $FW/XPCServices $FW/Versions/B/XPCServices
sign() { codesign --force --options runtime --timestamp --sign $IDENTITY "$@" }
sign $FW/Versions/B/Autoupdate
sign $FW/Versions/B/Updater.app
sign $FW
sign --entitlements Config/Referat.entitlements $APP

codesign --verify --deep --strict $APP
for f in $APP $APP/Contents/Frameworks/*(N) $FW/Versions/B/Autoupdate $FW/Versions/B/Updater.app; do
  info=$(codesign -dvvv --entitlements - $f 2>&1)
  [[ $info == *"Authority=Developer ID Application"* ]] || fail "$f mangler Developer ID"
  [[ $info == *"TeamIdentifier=$TEAM"* ]] || fail "$f har feil team"
  [[ $info == *"Timestamp="* ]] || fail "$f mangler tidsstempel"
  [[ $info == *"(runtime)"* ]] || fail "$f mangler hardened runtime"
  [[ $info != *"get-task-allow"* ]] || fail "$f har feilsøkingsrettighet"
done
[[ $(lipo -archs $APP/Contents/MacOS/Referat) == arm64 ]] || fail "Appen er ikke bare for Apple Silicon"
info() { plutil -extract $1 raw $APP/Contents/Info.plist }
for key in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
  [[ $(info $key) == true ]] || fail "$key er ikke slått på"
done
[[ $(info SUFeedURL) == $FEED ]] || fail "Feil adresse for oppdateringer"
[[ $(info SUPublicEDKey) == $($SPARKLE/generate_keys --account referat -p) ]] || fail "Sparkle-nøkkelen i nøkkelringen hører ikke til appen"
echo "Referat $VERSION ($BUILD) er signert med Developer ID"
[[ $MODE == --uten-notarisering ]] && exit 0

notarize() {
  local result id
  result=$(xcrun notarytool submit $1 --keychain-profile $PROFILE --wait --timeout 30m --output-format json)
  if [[ $(plutil -extract status raw -o - - <<< $result) != Accepted ]]; then
    echo $result >&2
    id=$(plutil -extract id raw -o - - <<< $result)
    xcrun notarytool log $id --keychain-profile $PROFILE >&2
    fail "Apple godkjente ikke $1"
  fi
}

DIR=dist/$VERSION
DMG=$DIR/Referat-$VERSION.dmg
rm -rf $DIR $OUT/dmg
mkdir -p $DIR $OUT/dmg

# Både appen og DMG-en får egen godkjenning, så begge åpnes uten nett.
ditto -c -k --keepParent $APP $OUT/notary.zip
notarize $OUT/notary.zip
xcrun stapler staple -q $APP
ditto $APP $OUT/dmg/Referat.app
ln -s /Applications $OUT/dmg/Programmer
hdiutil create -quiet -volname "Referat $VERSION" -srcfolder $OUT/dmg -fs APFS -format ULFO $DMG
codesign --timestamp --sign $IDENTITY $DMG
notarize $DMG
xcrun stapler staple -q $DMG
spctl -a -vv -t exec $APP
spctl -a -vv -t open --context context:primary-signature $DMG

cp $NOTES $DIR/Referat-$VERSION.md
$SPARKLE/generate_appcast --account referat --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix https://github.com/$REPO/releases/download/v$VERSION/ --link https://github.com/$REPO $DIR
rm $DIR/Referat-$VERSION.md
$SPARKLE/sign_update --account referat --verify $DIR/appcast.xml
for s in "<sparkle:bundleIdentifier>no.hellem.referat<" "<sparkle:version>$BUILD<" "sparkle:edSignature="; do
  grep -qF -- "$s" $DIR/appcast.xml || fail "appcast.xml mangler $s"
done
echo $COMMIT > $DIR/commit
echo "$PWD/$DIR"
