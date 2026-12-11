<div align="center">
    <img src="./Resources/AppIcon.svg" alt="LookHere のアイコン" width="128" height="128">
    <h1>LookHere</h1>
</div>

画面の上に直接描いて、見てほしい場所を示す Mac アプリ。画面共有中に、相手の視線を導くために使う。

- ⌥Tab でツールバーを出すと、その間だけ画面に描ける。もう一度押すと消えて、普段の操作に戻る
- 描く: ペン (P)、蛍光ペン (H)、自動で消える線 (F)、矢印 (A)、四角 (R)、塗りつぶした四角 (B)、楕円 (O)、テキスト (T。Return で改行、Esc で確定)
- 目印: 番号 (N)、ぼかし (M。ぼかしとモザイク、強さを選べる)、スポットライト (S)、カーソル強調（形は輪・線だけ・円・レーザー・指示棒から選べる）、クリックの効果（クリックした場所に、波紋かはじける線を出す。色はカーソル強調と別に選べる）
- 直す: 選択 (V) で動かす・大きさを変える・回す・色と太さを変える・Delete で消す。⌘Z で取り消し、⇧⌘Z でやり直し。矢印・図形・テキスト・番号のツールのままでも、描いたものの上を押せば掴める
- 色と太さは、ツールバーの隣に出る帯で変える。太さと、カーソル強調・クリックの効果の大きさは 5 段階から選ぶ。Shift を押しながら描くと、線はまっすぐに、図形は縦横が揃う。Shift を押しながら大きさを変えると、縦横の比を保つ
- 撮影 (C) で、描いた線ごと画面を撮る（範囲・ウィンドウ・画面全体）。クリップボードとデスクトップに保存する
- 描いている間も、スクロールは下のアプリにそのまま届く
- 設定は画面からでも `~/.config/lookhere/config.json` からでも変えられ、どちらも即座に反映される
- 設定の「一般」で、ログイン時に起動するようにできる
- 上のキーは既定のもの。設定の「ショートカット」で、押したキーに替えられる。カーソル強調・クリックの効果・全消去にもキーを付けられる

## インストール

```sh
curl -fsSL https://raw.githubusercontent.com/meltin/lookhere/main/install.sh | sh
```

macOS 26 以降の Apple シリコン搭載 Mac が必要。更新はアプリが自分で確認する（メニューバーの目のアイコン →「アップデートを確認…」でも確認できる）。

LookHere は自己署名の証明書で署名していて、Apple の公証は受けていない。上の curl で入れたものはそのまま開ける。[Releases](https://github.com/meltin/lookhere/releases) の `LookHere.zip` をブラウザで落とした場合は、初回だけ `xattr -dr com.apple.quarantine /Applications/LookHere.app` を実行する。

## 権限

描いている間もスクロールを下のアプリに通すために、「アクセシビリティ」の許可を使う。初めて ⌥Tab を押したときに macOS が尋ねる。許可しなくても描けるが、ツールバーが出ている間はスクロールできない。

撮影とぼかしには「画面収録」の許可を使う。初めて使うときに macOS が尋ねる。どちらも使わなければ要らない。

## 開発

```sh
scripts/create-signing-certificate.sh  # 初回だけ。許可をビルド間で保つための証明書を作る
scripts/bundle.sh                      # .build/LookHere.app を作る
swift test
```

方針は [docs/design.md](docs/design.md)、リリースの手順は [docs/releasing.md](docs/releasing.md)。
