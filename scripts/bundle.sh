#!/bin/sh
# .build/LookHere.app を作って署名する
set -eu
cd "$(dirname "$0")/.."
swift build -c release
app=.build/LookHere.app
mkdir -p "$app/Contents/MacOS"
cp .build/release/LookHere "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
# アクセシビリティの許可がビルドし直しても残るよう、この Mac にコード署名用の証明書があればそれを使う。
# なければ ad-hoc 署名（ビルドのたびに許可をやり直すことになる）
identity=$(security find-identity -v -p codesigning | awk '/^ *1\)/{print $2}')
codesign --force --sign "${identity:--}" "$app"
echo "$app"
