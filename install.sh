#!/bin/sh
# 最新の LookHere をインストールして開く:
#   curl -fsSL https://raw.githubusercontent.com/meltin/lookhere/main/install.sh | sh
# curl で取ったアプリには隔離の印が付かないので、Apple の署名がなくても macOS に止められない。
set -eu

url=https://github.com/meltin/lookhere/releases/latest/download/LookHere.zip
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "LookHere をダウンロードしています…"
curl -fsSL "$url" -o "$work/LookHere.zip"
ditto -x -k "$work/LookHere.zip" "$work"

# sudo なしで書けるなら /Applications（管理者はたいてい書ける）、だめなら ~/Applications
folder=/Applications
if [ ! -w "$folder" ]; then
  folder="$HOME/Applications"
  mkdir -p "$folder"
fi

# 動いているものがあると、古いファイルを開いたままになる
pkill -x LookHere 2>/dev/null && sleep 1 || true
rm -rf "$folder/LookHere.app"
ditto "$work/LookHere.app" "$folder/LookHere.app"
echo "$folder/LookHere.app にインストールしました"
open "$folder/LookHere.app"
