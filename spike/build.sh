#!/bin/zsh
# 使い方: spike/build.sh [バージョン]
# 検証用アプリを build/spike/ に作る。署名は検証専用の使い捨て証明書（専用キーチェーン内）で行う
set -euo pipefail
cd "$(dirname "$0")"
VERSION=${1:-0.0.1}
OUT="$PWD/../build/spike"; SIGN="$OUT/signing"; APP="$OUT/UtusiSpike.app"
KEYCHAIN="$SIGN/spike.keychain-db"
mkdir -p "$SIGN"; chmod 700 "$SIGN"
if [[ ! -f "$KEYCHAIN" ]]; then
  (umask 077; /usr/bin/openssl rand -hex 24 > "$SIGN/password")
  PW=$(<"$SIGN/password")
  cat > "$SIGN/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = utusi spike (throwaway)
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 365 -config "$SIGN/cert.cnf" \
    -keyout "$SIGN/key.pem" -out "$SIGN/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$SIGN/key.pem" -in "$SIGN/cert.pem" \
    -out "$SIGN/cert.p12" -passout "file:$SIGN/password"
  security create-keychain -p "$PW" "$KEYCHAIN"
  security unlock-keychain -p "$PW" "$KEYCHAIN"
  security import "$SIGN/cert.p12" -k "$KEYCHAIN" -P "$PW" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KEYCHAIN" >/dev/null
  rm "$SIGN/key.pem" "$SIGN/cert.p12"
fi
security unlock-keychain -p "$(<"$SIGN/password")" "$KEYCHAIN"
swift build -c release
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/UtusiSpike" "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.utusi.spike</string>
<key>CFBundleName</key><string>UtusiSpike</string>
<key>CFBundleExecutable</key><string>UtusiSpike</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
ID=$(/usr/bin/openssl x509 -in "$SIGN/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
codesign --force --sign "$ID" --keychain "$KEYCHAIN" --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "built: $APP ($VERSION)"
