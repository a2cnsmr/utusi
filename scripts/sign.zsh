# 専用のキーチェーンにある証明書で署名する（build-app.sh と build-release.sh から読み込む）
# 使い方: sign_app <証明書の SHA-1> <キーチェーン> <アプリ>
# 保護中の鍵をメモリに持つので、他のプロセスが中を調べられないよう Hardened Runtime を有効にする
#
# macOS 26 の codesign は、検索対象にないキーチェーンの証明書を --keychain だけでは見つけられない。
# その時だけ検索対象に一時的に加え、署名が終わったら（失敗しても）元に戻す
sign_app() {
  local id=$1 keychain=$2 app=$3 result=0
  if codesign --force --options runtime --sign "$id" --keychain "$keychain" --timestamp=none "$app" 2>/dev/null; then return 0; fi
  local -a before
  before=("${(@f)$(security list-keychains -d user | sed 's/^ *"//; s/"$//')}")
  {
    security list-keychains -d user -s "$keychain" "${before[@]}"
    codesign --force --options runtime --sign "$id" --keychain "$keychain" --timestamp=none "$app" || result=$?
  } always {
    security list-keychains -d user -s "${before[@]}"
  }
  return $result
}
