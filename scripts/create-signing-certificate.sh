#!/bin/sh
# scripts/bundle.sh が署名に使う自己署名の証明書を、ログインキーチェーンに1回だけ作る。
# 同じ証明書で署名したビルドは macOS から同じアプリに見えるので、アクセシビリティなどの許可が
# ビルドし直しても更新しても残る。ad-hoc 署名のビルドは毎回別のアプリになる。
# 証明書をコード署名用に信頼させるため、macOS がパスワードを1回尋ねる。
set -eu

name="LookHere Self-Signed"
keychain="$HOME/Library/Keychains/login.keychain-db"

# 使える状態: 鍵と一緒にキーチェーンにあり、コード署名用に信頼されていて、期限内
if security find-identity -v -p codesigning | grep -qF "\"$name\""; then
  echo "「${name}」は用意済みです。"
  exit 0
fi
# パスワードの入力で止めた前回の続き: 証明書はあるので、信頼だけを付ける
if security find-certificate -a -c "$name" "$keychain" 2>/dev/null |
  grep -qF "\"labl\"<blob>=\"$name\""; then
  cert="$(mktemp)"
  trap 'rm -f "$cert"' EXIT
  security find-certificate -c "$name" -p "$keychain" >"$cert"
  security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$cert"
  if security find-identity -v -p codesigning | grep -qF "\"$name\""; then
    echo "「${name}」をコード署名用に信頼させました。"
    exit 0
  fi
  echo "「${name}」はログインキーチェーンにありますが、署名に使えません（期限切れか、鍵がありません）。" >&2
  echo "キーチェーンアクセスで削除してから、もう一度実行してください。" >&2
  exit 1
fi

# 秘密鍵がディスクに置かれるのはこのフォルダーの中だけ。終了時に消す
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cat >"$work/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

# macOS 付属の LibreSSL を使う。`security import` が読める PKCS#12 を作るため
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/cert.cnf" \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
password="$(/usr/bin/openssl rand -hex 16)"
# -name は鍵の名前。macOS の確認ダイアログに出る（付けないと "identity" になる）
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
  -out "$work/identity.p12" -passout "pass:$password"

# -T で codesign に鍵の使用を許す。最初のビルドで「codesign がキーにアクセスしようとしています」と
# 出たら「常に許可」を選ぶ（codesign にこの鍵1つだけを使わせる許可）
security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
# codesign は、コード署名用に信頼された証明書でしか署名しない。パスワードを尋ねられるのはここ
security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$work/cert.pem"

echo "「${name}」を作りました。これ以降 scripts/bundle.sh はこの証明書で署名します。"
echo "古い署名への許可が残っていると効かないので、次の1回だけ許可をやり直してください:"
echo "  tccutil reset Accessibility io.github.meltin.lookhere"
echo "そのあとビルドして起動し、アクセシビリティを許可します。以降のビルドでは許可が残ります。"
