#!/bin/bash
# Build a separate universal, hardened app. No installation, release upload or Git operations.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${FLIGHTDECK_DEVELOPER_ID:?Set the Developer ID Application identity}"
: "${FLIGHTDECK_NOTARY_PROFILE:?Set a notarytool keychain profile}"
name=$(awk -F'"' '/^let product = / {print $2}' Sources/Search.swift)
work=".build/distribution"
mkdir -p "$work" dist
export TMPDIR="$PWD/.build/tmp"
mkdir -p "$TMPDIR"
stage=$(mktemp -d "$work/stage.XXXXXX")
FLIGHTDECK_DISTRIBUTION=1 bash scripts/build.sh
app="$work/$name.app"
codesign --verify --strict --all-architectures "$app"
archs=$(lipo -archs "$app/Contents/MacOS/$name")
for arch in arm64 x86_64; do [[ " $archs " == *" $arch "* ]] || exit 1; done
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
image="$work/$name-$version.dmg"
ditto "$app" "$stage/$name.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -ov -volname "$name" -srcfolder "$stage" -format UDZO "$image"
codesign --force --timestamp --sign "$FLIGHTDECK_DEVELOPER_ID" "$image"
codesign --verify --strict "$image"
xcrun notarytool submit "$image" --keychain-profile "$FLIGHTDECK_NOTARY_PROFILE" --wait --timeout 15m --output-format json > "$work/submission.json"
test "$(plutil -extract status raw "$work/submission.json")" = Accepted
xcrun stapler staple "$image"
xcrun stapler validate "$image"
spctl -a -t open --context context:primary-signature "$image"
hdiutil verify -quiet "$image"
cp "$image" "dist/$name-$version.dmg"
(cd dist && shasum -a 256 "$name-$version.dmg" > "$name-$version.dmg.sha256")
