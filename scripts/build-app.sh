#!/bin/zsh
# 開発版の「utusi dev.app」を build/ に作る。
# 初回に開発専用の自己署名証明書を .signing/ に作り、以後は同じものを使う
# （署名が変わると、アクセシビリティの許可をやり直すことになるため）。
# 普段のキーチェーンやシステム設定は変更しない。配布版の署名には使わない
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG=${1:-release}
APP="build/utusi dev.app"
SIGN="$PWD/.signing"
KEYCHAIN="$SIGN/dev.keychain-db"

if [[ ! -f "$SIGN/ready" ]]; then
  echo "開発用の証明書を作成します: $SIGN"
  if [[ -f "$KEYCHAIN" ]]; then security delete-keychain "$KEYCHAIN"; fi
  mkdir -p "$SIGN"; chmod 700 "$SIGN"
  (umask 077; /usr/bin/openssl rand -hex 24 > "$SIGN/password")
  PW=$(<"$SIGN/password")
  cat > "$SIGN/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = utusi development
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  (umask 077
   /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$SIGN/cert.cnf" \
     -keyout "$SIGN/key.pem" -out "$SIGN/cert.pem" 2>/dev/null
   /usr/bin/openssl pkcs12 -export -inkey "$SIGN/key.pem" -in "$SIGN/cert.pem" \
     -out "$SIGN/cert.p12" -passout "file:$SIGN/password")
  security create-keychain -p "$PW" "$KEYCHAIN"
  security unlock-keychain -p "$PW" "$KEYCHAIN"
  security import "$SIGN/cert.p12" -k "$KEYCHAIN" -P "$PW" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KEYCHAIN" >/dev/null
  rm "$SIGN/key.pem" "$SIGN/cert.p12"
  touch "$SIGN/ready"
fi

swift build -c "$CONFIG" --product Utusi
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Utusi"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Utusi"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.utusi.dev "$APP/Contents/Info.plist"
plutil -replace CFBundleName -string "utusi dev" "$APP/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "utusi dev" "$APP/Contents/Info.plist"

security unlock-keychain -p "$(<"$SIGN/password")" "$KEYCHAIN"
ID=$(/usr/bin/openssl x509 -in "$SIGN/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
codesign --force --sign "$ID" --keychain "$KEYCHAIN" --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "built: $PWD/$APP"
