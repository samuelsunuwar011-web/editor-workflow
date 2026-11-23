#!/bin/zsh
# One time: makes a local code-signing certificate in your login keychain, so every build of Editor Workflow
# has the same signature and macOS keeps its Accessibility (keyboard cleaning) permission after updates.
# Local only: it is not an Apple Developer ID and does not affect Gatekeeper.
set -euo pipefail
NAME="Editor Workflow Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then echo "Already set up: $NAME"; exit 0; fi
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
cat > "$D/cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CFG
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$D/key.pem" -out "$D/cert.pem" -days 3650 -config "$D/cfg" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$D/key.pem" -in "$D/cert.pem" -out "$D/id.p12" -passout pass:ew -name "$NAME"
security import "$D/id.p12" -k ~/Library/Keychains/login.keychain-db -P ew -T /usr/bin/codesign
echo "Created $NAME. Rebuild and reinstall; then allow Accessibility once more, for the last time."
