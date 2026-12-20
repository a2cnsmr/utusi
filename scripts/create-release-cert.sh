#!/bin/zsh
# 配布版の署名に使う自己署名証明書を、一度だけ作る。
# .signing/release/ に utusi-release.p12 と password ができる（git 管理外）。
# 失うと同じ署名ができなくなり、利用者全員がアクセシビリティの許可をやり直すことになる。必ず別の場所にも保管する
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=.signing/release
FINGERPRINT=Resources/release-cert.sha1
if [[ -e "$OUT" || -e "$FINGERPRINT" ]]; then
  echo "証明書は作成済みです。作り直すと、利用者の許可が引き継がれなくなります" >&2
  exit 1
fi
umask 077
mkdir -p "$OUT"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = utusi release
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl rand -hex 24 | tr -d '\n' > "$OUT/password"
/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 7300 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$OUT/utusi-release.p12" -passout "file:$OUT/password"
umask 022
/usr/bin/openssl x509 -in "$TMP/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' > "$FINGERPRINT"
echo "作成しました: $OUT/utusi-release.p12, $OUT/password"
echo "指紋: $(<"$FINGERPRINT")"
