#!/usr/bin/env bash
# Compila FreeFlow para Apple Silicon e Intel, lo firma con Developer ID, lo notariza y deja
# build/FreeFlow.dmg y build/release-notes.md. No publica nada.
# Uso: NOTARY_KEY=<AuthKey.p8> NOTARY_KEY_ID=<id> NOTARY_ISSUER_ID=<id> build-release.sh <versión>
set -euo pipefail

version="${1:?Falta la versión}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Versión no válida: $version" >&2; exit 2; }
: "${NOTARY_KEY:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}"
identity="${CODESIGN_IDENTITY:-Developer ID Application: David Lopez (T5TC78YWL2)}"

[[ -f "$NOTARY_KEY" ]] || { echo "No existe $NOTARY_KEY" >&2; exit 2; }
NOTARY_KEY="$(realpath "$NOTARY_KEY")"

cd "$(dirname "$0")/../.."
.github/scripts/changelog-section.sh "$version" >/dev/null
[[ -z "$(git status --porcelain)" ]] || { echo "Hay cambios sin guardar." >&2; exit 1; }
trap 'git checkout -q -- Info.plist' EXIT

plutil -replace CFBundleShortVersionString -string "$version" Info.plist
plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" Info.plist
plutil -replace FreeFlowBuildTag -string "v$version" Info.plist

make clean
make ARCH=universal APP_NAME=FreeFlow BUNDLE_ID=com.zachlatta.freeflow CODESIGN_IDENTITY="$identity"
.github/scripts/changelog-section.sh "$version" > build/release-notes.md

notarize() {
  xcrun notarytool submit "$1" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
    --issuer "$NOTARY_ISSUER_ID" --wait
}

app="build/FreeFlow.app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" build/FreeFlow.zip
notarize build/FreeFlow.zip
xcrun stapler staple "$app"

mkdir -p build/dmg
ditto "$app" build/dmg/FreeFlow.app
ln -s /Applications build/dmg/Applications
hdiutil create -volname FreeFlow -srcfolder build/dmg -fs HFS+ -format UDZO build/FreeFlow.dmg
codesign --sign "$identity" --timestamp build/FreeFlow.dmg
notarize build/FreeFlow.dmg
xcrun stapler staple build/FreeFlow.dmg

spctl -a -vv "$app"
spctl -a -vv -t open --context context:primary-signature build/FreeFlow.dmg
shasum -a 256 build/FreeFlow.dmg
