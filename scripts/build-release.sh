#!/bin/zsh
# 配布版の build/utusi.app を作り、配布用の証明書で署名する。
# GitHub Actions では環境変数 SIGNING_P12_BASE64 と SIGNING_P12_PASSWORD を使い、
# 手元では .signing/release/ の証明書を使う。署名用のキーチェーンは終了時に消す
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/utusi.app
EXPECTED=$(<Resources/release-cert.sha1)

# ビルド中のプロセスに秘密情報を渡さない
P12_BASE64=${SIGNING_P12_BASE64:-}; P12_PASSWORD=${SIGNING_P12_PASSWORD:-}
unset SIGNING_P12_BASE64 SIGNING_P12_PASSWORD

TMP=$(mktemp -d); KEYCHAIN="$TMP/release.keychain-db"
cleanup() { security delete-keychain "$KEYCHAIN" 2>/dev/null || true; rm -rf "$TMP"; }
trap cleanup EXIT
if [[ -n "$P12_BASE64" ]]; then
  (umask 077; print -rn -- "$P12_BASE64" | base64 -D > "$TMP/cert.p12")
elif [[ -f .signing/release/utusi-release.p12 ]]; then
  (umask 077; cp .signing/release/utusi-release.p12 "$TMP/cert.p12")
  P12_PASSWORD=$(<.signing/release/password)
else
  echo "配布用の証明書がありません（SIGNING_P12_BASE64 または .signing/release/）" >&2
  exit 1
fi

swift build -c release --product Utusi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Utusi" "$APP/Contents/MacOS/Utusi"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$APP/Contents/Info.plist"

KEYCHAIN_PASSWORD=$(/usr/bin/openssl rand -hex 24)
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$TMP/cert.p12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
# 指紋で指定するので、違う証明書が入っていればここで失敗する
codesign --force --sign "$EXPECTED" --keychain "$KEYCHAIN" --timestamp=none "$APP"
codesign --verify --strict -R="identifier \"local.utusi.app\" and certificate leaf = H\"$EXPECTED\"" "$APP"
echo "built: $PWD/$APP"
