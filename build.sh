#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
DEST="${1:-$PWD/build}"
mkdir -p "$DEST"
# Sign before giving the bundle an .app suffix. Synced folders can attach FinderInfo.
APP="$PWD/build/Products/Unsigned"
SDK="${MACSENSE_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
if [[ ! -d "$SDK" ]]; then SDK="$(xcrun --sdk macosx --show-sdk-path)"; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
if [[ ! -s "$APP/Contents/Resources/MacSense.icns" || Icon.swift -nt "$APP/Contents/Resources/MacSense.icns" ]]; then
    mkdir -p build/MacSense.iconset
    xcrun swift -sdk "$SDK" Icon.swift build/MacSense.iconset
    iconutil -c icns build/MacSense.iconset -o "$APP/Contents/Resources/MacSense.icns"
fi
OPTIONS=(-O -whole-module-optimization)
if [[ "${MS_DEBUG:-0}" == 1 ]]; then OPTIONS=(-Onone -whole-module-optimization); fi
compile_macsense_slice() {
    local arch="$1"
    xcrun swiftc -sdk "$SDK" -swift-version 6 -target "$arch-apple-macos26.0" -module-name MacSense \
        -file-prefix-map "$PWD=/MacSense" -debug-prefix-map "$PWD=/MacSense" \
        "${OPTIONS[@]}" -import-objc-header Sources/ArchiveAPI.h -larchive -parse-as-library Sources/*.swift -o "$PWD/build/MacSense-$arch"
}
if [[ "${MS_UNIVERSAL:-0}" == 1 ]]; then
    compile_macsense_slice x86_64 &
    intel=$!
    compile_macsense_slice arm64
    wait "$intel"
    xcrun lipo -create build/MacSense-arm64 build/MacSense-x86_64 -output "$APP/Contents/MacOS/MacSense"
else
    native="$(uname -m)"
    compile_macsense_slice "$native"
    cp "build/MacSense-$native" "$APP/Contents/MacOS/MacSense"
fi
codesign --force --sign - --options runtime --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"
/usr/bin/ditto --noextattr --norsrc "$APP" "$DEST/MacSense.app"
codesign --verify --deep "$DEST/MacSense.app"
echo "$DEST/MacSense.app"
