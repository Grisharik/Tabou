#!/usr/bin/env bash
# Signs what the build job made. The key is only ever used here, by the tools
# of the Android SDK: no package, plugin or test of the app runs next to it.
#
#   SIGNING_KEY=... tool/sign_release.sh app.apk sandbox.apk out.apk VERSION
#
# SIGNING_KEY is made by tool/signing_secret.sh.
set -euo pipefail
umask 077

# The certificate of every version so far. Android refuses updates by another.
cert=d5b1333e18d61d05d353c85e74ae963eed5c07de67d93243eb0810c3dbec0fb5

app=$1 sandbox=$2 out=$(realpath -m "$3") version=$4
[ -n "${SIGNING_KEY:-}" ] || {
  echo "::error::No SIGNING_KEY secret: Settings → Secrets and variables → Actions"
  exit 1
}
[ -z "${BUILD_TOOLS:-}" ] || PATH=$BUILD_TOOLS:$PATH

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tr -d '[:space:]' <<<"$SIGNING_KEY" | base64 -d >"$work/key" 2>/dev/null || {
  echo "::error::The SIGNING_KEY secret was not pasted completely"
  exit 1
}
unset SIGNING_KEY
value() { sed -n "s/^$1=//p" "$work/key"; }
value keystore | base64 -d >"$work/key.jks"
KS_PASS=$(value storePassword) KEY_PASS=$(value keyPassword)
alias=$(value keyAlias)
export KS_PASS KEY_PASS
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo "::add-mask::$KS_PASS"
  echo "::add-mask::$KEY_PASS"
fi

sign() {
  apksigner sign --ks "$work/key.jks" --ks-key-alias "$alias" \
    --ks-pass env:KS_PASS --key-pass env:KEY_PASS \
    --v1-signing-enabled false --v2-signing-enabled true \
    --v3-signing-enabled false --v4-signing-enabled false \
    --out "$2" "$1"
}
check() { # file package
  apksigner verify --print-certs "$1" >"$work/certs"
  [ "$(grep -c 'certificate SHA-256 digest' "$work/certs")" = 1 ]
  grep -q "certificate SHA-256 digest: $cert" "$work/certs" || {
    echo "::error::$2 is signed with the wrong key"
    exit 1
  }
  aapt2 dump badging "$1" >"$work/badging"
  grep -q "^package: name='$2' " "$work/badging"
}

# The environment travels inside Tabou, signed with the same key.
mkdir "$work/assets"
zipalign -P 16 4 "$sandbox" "$work/sandbox.apk"
sign "$work/sandbox.apk" "$work/assets/sandbox.apk"
check "$work/assets/sandbox.apk" dev.tabou.sandbox

cp "$app" "$work/app.apk"
if unzip -l "$work/app.apk" | grep 'assets/sandbox.apk' >/dev/null; then
  echo "::error::The unsigned APK already contains the environment"
  exit 1
fi
(cd "$work" && zip -q -X app.apk assets/sandbox.apk)
zipalign -P 16 4 "$work/app.apk" "$work/aligned.apk"
sign "$work/aligned.apk" "$out"

zipalign -c -P 16 4 "$out"
check "$out" dev.tabou.app
grep -q " versionName='$version' " "$work/badging" || {
  echo "::error::The version in the APK is not $version"
  exit 1
}
head -1 "$work/badging"
chmod 644 "$out"
