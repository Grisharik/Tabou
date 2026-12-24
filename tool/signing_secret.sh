#!/usr/bin/env bash
# Packs a key for the SIGNING_KEY secret of GitHub Actions into one line.
# Anyone who has that line can sign updates of Tabou: keep it out of git.
#
#   tool/signing_secret.sh key.properties release.jks > secret.txt
set -euo pipefail
{
  grep -E '^(storePassword|keyPassword|keyAlias)=' "$1"
  echo "keystore=$(base64 -w0 "$2")"
} | base64 -w0
