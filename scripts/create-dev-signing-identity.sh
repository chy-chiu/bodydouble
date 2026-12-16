#!/usr/bin/env bash
# Creates a self-signed "BodyDouble Dev" code-signing identity in your login keychain, once.
# Why: ad-hoc signed builds get a new code hash on every rebuild, and macOS forgets the
# Screen Recording / Accessibility grants for each new hash. A stable identity keeps them.
# macOS asks for your login password to trust the certificate for code signing.
set -euo pipefail

NAME="BodyDouble Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists. Nothing to do."
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf" >/dev/null 2>&1
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -name "$NAME" -out "$WORK/identity.p12" -passout pass:bodydouble >/dev/null 2>&1

security import "$WORK/identity.p12" -k "$KEYCHAIN" -P bodydouble -T /usr/bin/codesign >/dev/null
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

echo "Created \"$NAME\". Now run scripts/build-dev-app.sh, then grant Screen Recording and"
echo "Accessibility one last time (remove any old BodyDouble entries in System Settings first)."
