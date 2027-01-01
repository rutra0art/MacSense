#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/Products/Unsigned"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
pub="$(awk -F '"' '/static let publicKey = / { print $2; exit }' Sources/Releases8.swift)"
test -n "$pub"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = local.macsense.desktop
codesign --verify --deep --strict --all-architectures "$app"
destination="${1:-$PWD/build}"
test -d "$destination"
tmp="$(mktemp -d /private/tmp/MacSense-release.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
ditto --noextattr --norsrc "$app" "$tmp/MacSense.app"
ditto -c -k --keepParent --noextattr --norsrc "$tmp/MacSense.app" "$tmp/payload.zip"
sdk="${MACSENSE_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
if [[ ! -d "$sdk" ]]; then sdk="$(xcrun --sdk macosx --show-sdk-path)";fi
xcrun swift -sdk "$sdk" -swift-version 6 script/sign-update.swift "$version" "$tmp/payload.zip" "$destination/MacSense-$version.msupdate" "$pub"
chmod 644 "$destination/MacSense-$version.msupdate"
echo "MacSense-$version.msupdate"
