# 開発への参加

## PR のタイトル

PR のタイトルは [Conventional Commits](https://www.conventionalcommits.org/ja/v1.0.0/) の形式で書いてください。PR は squash merge で取り込み、タイトルがそのままコミットメッセージになります。CI がタイトルの形式を検査します。

```
feat: スニペットに日付の変数を追加する
fix: 検索中に選択した行がずれる問題を直す
feat!: 履歴の保存形式を変える      ← 互換性のない変更は ! を付ける
```

| 種類 | 使う場面 | リリースノート | バージョン |
|---|---|---|---|
| `feat` | 機能の追加 | 新機能 | minor を上げる |
| `fix` | 不具合の修正 | 不具合の修正 | patch を上げる |
| `perf` | 性能の改善 | 性能の改善 | patch を上げる |
| `revert` | 変更の取り消し | 取り消し | patch を上げる |
| `docs` `refactor` `test` `build` `ci` `chore` | 利用者に見えない変更 | 載せない | 上げない |

1.0.0 に達するまでは、`!` を付けた変更でも minor を上げます。

ブランチ名と、ブランチ内のコミットメッセージには形式の決まりはありません。

## バージョンとリリース

- 改修の PR では、バージョン（`Resources/Info.plist` の `CFBundleShortVersionString`）、`CHANGELOG.md`、`.release-please-manifest.json` を**編集しないでください**
- `Resources/Info.plist` のバージョンの行末にある `<!-- x-release-please-version -->` は release-please の目印です。消さないでください
- main にマージされるたびに、[release-please](https://github.com/googleapis/release-please) が「次のリリース PR」を自動で作成・更新します。この PR に、バージョンの更新と `CHANGELOG.md` の追記が含まれます
- メンテナーがリリース PR をマージすると、タグ `vX.Y.Z` と GitHub Release が作られます
- 続けて、ワークフロー（`.github/workflows/release-zip.yml`）が承認待ちになります。メンテナーが Actions の画面で承認すると、タグからアプリをビルドし、`utusi-X.Y.Z.zip` をリリースに添付します。リリースノートにはインストール手順と zip の SHA-256 を追記します
- zip の添付に失敗した時や作り直す時は、Actions の「release-zip」をタグを指定して手動で実行します

## 配布版の署名

配布版は、すべて同じ自己署名証明書で署名します。アクセシビリティの許可が証明書に紐づくため、証明書が変わると、利用者全員が許可をやり直すことになります。

- `scripts/create-release-cert.sh` で作った証明書を、GitHub の Environment「release」の Secrets（`SIGNING_P12_BASE64` と `SIGNING_P12_PASSWORD`）に登録しています。リポジトリ全体の Secrets には置きません
- Environment「release」は、メンテナーの承認を必須にし、`main` からの実行だけを許可します
- ワークフローで使う外部の Action は、タグではなくコミットの SHA で指定します。更新する時は、行末のコメントのバージョンも直してください
- 証明書の指紋を `Resources/release-cert.sha1` に置き、違う証明書では署名しないようにしています
- 証明書と秘密鍵、パスワードはコミットしないでください
