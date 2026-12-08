#!/bin/sh
# リリースのファイルを .build/dist に作る: LookHere.zip と appcast.xml。
# どちらも GitHub のリリース v<version> に添付する。公開（gh release create）は手で行う。
# scripts/create-signing-certificate.sh の証明書と、Sparkle の EdDSA 鍵（generate_keys）が
# キーチェーンに要る。
set -eu
cd "$(dirname "$0")/.."

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
sh scripts/bundle.sh >&2
app=.build/LookHere.app
# ad-hoc のビルドを配ると、更新のたびにアクセシビリティの許可が外れる
if ! codesign -dvv "$app" 2>&1 | grep -qF 'Authority=LookHere Self-Signed'; then
  echo "「LookHere Self-Signed」で署名されていません。scripts/create-signing-certificate.sh を実行してください。" >&2
  exit 1
fi

out=.build/dist
rm -rf "$out"
mkdir -p "$out"
# 名前に版を入れない。releases/latest/download/LookHere.zip が常に最新を指し、install.sh がそれを取る。
# 各版の zip へは、appcast がタグ経由でたどる
zip="$out/LookHere.zip"
ditto -c -k --keepParent "$app" "$zip"
# zip から取り出したものが検証に通らないと、Sparkle はインストールを拒む
check="$(mktemp -d)"
trap 'rm -rf "$check"' EXIT
ditto -x -k "$zip" "$check"
codesign --verify --deep --strict "$check/LookHere.app"

.build/artifacts/sparkle/Sparkle/bin/generate_appcast \
  --download-url-prefix "https://github.com/meltin/lookhere/releases/download/v$version/" "$out"
echo "$out"
