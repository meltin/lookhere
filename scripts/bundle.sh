#!/bin/sh
# .build/LookHere.app を作り、ad-hoc 署名する
set -eu
cd "$(dirname "$0")/.."
swift build -c release
app=.build/LookHere.app
mkdir -p "$app/Contents/MacOS"
cp .build/release/LookHere "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
codesign --force --sign - "$app"
echo "$app"
