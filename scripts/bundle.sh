#!/bin/sh
# arm64 のリリースビルドを .build/LookHere.app にまとめて署名する
set -eu
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --product LookHere
bin="$(swift build -c release --arch arm64 --show-bin-path)"

app=.build/LookHere.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin/LookHere" "$app/Contents/MacOS/LookHere"
cp Info.plist "$app/Contents/Info.plist"
# アプリ内の更新に使う Sparkle。ditto はフレームワークの中のシンボリックリンクを保つ。
# XPC サービスはサンドボックスのアプリ用で、LookHere には要らない
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$bin/Sparkle.framework" "$framework"
rm -rf "$framework/XPCServices" "$framework/Versions/B/XPCServices"
cp .build/checkouts/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE.txt"

# scripts/create-signing-certificate.sh の証明書がキーチェーンにあればそれで署名する。
# 同じ証明書で署名したビルドは macOS から同じアプリに見えるので、アクセシビリティの許可が残る。
# なければ ad-hoc 署名（クローン直後や CI）。Sparkle の部品から外側へ、同じ署名で順に署名する
identity="LookHere Self-Signed"
sign() {
  for path in "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework" "$app"; do
    codesign --force --sign "$1" "$path" || return 1
  done
}
if security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$identity\"" && sign "$identity"; then
  echo "「${identity}」で署名しました。" >&2
else
  echo "ad-hoc で署名しました（「${identity}」がありません）。ビルドのたびにアクセシビリティの許可をやり直すことになります。" >&2
  sign -
fi
echo "$app"
