<img src="Resources/icon.png" width="128" alt="utusi のアイコン">

# utusi

[![release](https://img.shields.io/github/v/release/a2cnsmr/utusi?label=release)](https://github.com/a2cnsmr/utusi/releases/latest)
[![license](https://img.shields.io/github/license/a2cnsmr/utusi)](LICENSE)
![macOS](https://img.shields.io/badge/macOS-26%2B%20%C2%B7%20Apple%20Silicon-black?logo=apple)

**Copy. Keep. Reuse.** — Snippets & Clipboard History

ショートカットでパネルを開き、スニペット（定型文）やクリップボードの履歴を選んで、
作業中のアプリにそのままペーストする macOS の常駐アプリです。よく使う機能だけに絞っています。

A small macOS menu bar app for snippets and clipboard history. Open the panel with a shortcut,
pick an item, and paste it right where you were typing.

## できること

- **スニペット**: 登録、検索、編集、削除
- **スニペットの読み込みと書き出し**: 設定から JSON ファイルで行えます。他のランチャーアプリなどから
  書き出したファイルも、[対応する形式](#スニペットのファイル形式)なら読み込めます
- **クリップボード履歴**: テキストと画像を50件まで。同じ内容は1件にまとめます
- **キーボードだけで操作**: 開いて、選んで、ペーストするまでマウスは不要です

## 動作環境

- macOS 26 以降（Apple Silicon）
- ビルドには Xcode（Swift 6）が必要

## インストール

[Releases](https://github.com/a2cnsmr/utusi/releases) から `utusi-x.y.z.zip` をダウンロードして展開し、
`utusi.app` を「アプリケーション」フォルダに移してください。

このアプリは Apple の公証を受けていないため、ダウンロードした版を初めて開くときは macOS にブロックされます。
次のどちらかで開いてください。**新しい版に更新するたびに、この手順が必要です。**

- 一度開こうとした後、「システム設定」→「プライバシーとセキュリティ」→「このまま開く」を選ぶ
- ターミナルで `xattr -dr com.apple.quarantine /Applications/utusi.app` を実行する

### アクセシビリティの許可

選んだ内容を作業中のアプリへペーストするために、utusi は ⌘V を自動で送ります。これには
「システム設定」→「プライバシーとセキュリティ」→「アクセシビリティ」での許可が必要です。
許可しない場合はコピーだけを行うので、自分で ⌘V を押してペーストできます。

## 使い方

| キー | 動作 |
|---|---|
| ⌥⇧Space | パネルを開く・閉じる（設定で変更できます） |
| ↑ / ↓ | 選ぶ |
| Enter | 決定、ペースト |
| Esc | 戻る、閉じる |
| ⌘E | スニペットを編集 |
| ⌘S | 履歴のテキストをスニペットに登録 |
| ⌘⌫ | スニペットや履歴を削除 |
| ⌘Enter | スニペットを保存 |
| ⌘, | 設定を開く |

設定、記録の一時停止と再開、アップデートの確認は、メニューバーのアイコンから行えます。

### スニペットのファイル形式

`name`（名前）と `text`（本文）を持つ項目の配列を、JSON で書いたものです。

```json
[
  { "name": "挨拶", "text": "お世話になっております。" }
]
```

ほかの項目（キーワードやタグなど）は読み込みません。本文の `{date}` などの変数は、ただの文字として登録します。

## プライバシー

- コピーしたテキストと画像は、この Mac の `~/Library/Application Support/utusi/` にだけ保存します。
  アプリ独自の暗号化は行いません
- 通信するのは、メニューの「アップデートを確認…」を選んだ時だけです。コピーした内容は送りません
- パスワードマネージャーなどが「機密」「一時的」の印を付けた内容は記録しません。
  **印を付けないアプリもある**ため、必要に応じて設定の「記録しないアプリ」に追加してください
- スニペットを書き出したファイルは暗号化されません。保管場所に注意してください
- 履歴は1件ずつでも、設定からまとめてでも削除できます

## アンインストール

utusi を終了し、`utusi.app` と `~/Library/Application Support/utusi/` を削除してください。
「ログイン時に起動」を使っている場合は、先に設定でオフにしてください。

## ビルド

```sh
scripts/build-app.sh      # build/utusi dev.app ができる（開発版。データは配布版と別）
swift test                # テスト
```

詳しい仕様は [SPEC.md](SPEC.md)、開発への参加は [CONTRIBUTING.md](CONTRIBUTING.md) を参照してください。

## ライセンス

[MIT](LICENSE)
