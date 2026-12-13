#!/usr/bin/env bash
# Makes order-api's two RSA key pairs (gitignored, new every lab; nothing to store):
#
#   keys/access.pem      signs ACCESS tokens. Its public half (keys/access.pub.pem) goes into
#                        kong.yml, so Kong accepts the shop's access tokens.
#   keys/id.pem          signs ID tokens. Kong never gets its public half, so an ID token sent to
#                        the API fails Kong's signature check with 401, like a Cognito ID token.
#
# Private keys are PKCS#8 PEM ("BEGIN PRIVATE KEY"), the format the service reads.
# Safe to re-run: existing keys are kept unless you pass --force.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p keys
umask 077
for k in access id; do
  if [[ -s "keys/$k.pem" && "${1:-}" != "--force" ]]; then
    echo "keys/$k.pem exists (use --force to replace)"
  else
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "keys/$k.pem" 2>/dev/null
    echo "made keys/$k.pem"
  fi
  openssl pkey -in "keys/$k.pem" -pubout -out "keys/$k.pub.pem"
done
