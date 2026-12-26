#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
app=build/ReadingVoiceMemo.app
mkdir -p "$app/Contents/MacOS" build/swift-cache
cp src/MenuBar/Info.plist "$app/Contents/Info.plist"
arch=$(uname -m)
swiftc -target "$arch-apple-macos26.0" -module-cache-path "$PWD/build/swift-cache" src/MenuBar/*.swift \
    -o "$app/Contents/MacOS/ReadingVoiceMemo"
codesign --force --sign - "$app"
