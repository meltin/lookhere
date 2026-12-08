# リリースの手順

リリースは、署名に使う2つの鍵を持つ Mac で作る。`scripts/create-signing-certificate.sh` の証明書と、Sparkle の EdDSA 鍵（`swift build` のあと `.build/artifacts/sparkle/Sparkle/bin/generate_keys` で1回だけ作る）。どちらもリポジトリには入れない。EdDSA 鍵は控えを取っておく（`generate_keys -x <ファイル>`）。失うと、インストール済みのアプリが受け入れる更新を作れなくなる。

1. `Info.plist` の `CFBundleShortVersionString` を上げ、`CFBundleVersion` を1つ増やす。Sparkle は `CFBundleVersion` が今より大きいリリースだけを更新として出す
2. `scripts/make-release.sh` を実行する。アプリをビルドし、証明書で署名されていなければ止まる。`.build/dist` に `LookHere.zip` と、その EdDSA 署名を書いた `appcast.xml` ができる
3. 2つとも添付して公開する: `gh release create v<version> --title "LookHere <version>" --notes "…" .build/dist/LookHere.zip .build/dist/appcast.xml`。どのリリースにも `appcast.xml` が要る。アプリは最新のリリースからフィードを読むので、ないと更新の確認が失敗する
