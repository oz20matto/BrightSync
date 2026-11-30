#!/bin/zsh
# Create a STABLE self-signed code-signing certificate in the "login"
# keychain, so the Accessibility permission granted to BrightSync stays valid
# across rebuilds (the signature does not change identity).
# Run once.
set -e
CN="BrightSync Self-Signed"
KC="$HOME/Library/Keychains/login.keychain-db"

if security find-identity 2>/dev/null | grep -q "$CN"; then
  echo "Identity already present: \"$CN\""
  exit 0
fi

TMP=$(mktemp -d)
# ALWAYS remove the temp dir (it holds key.pem, the signing private key)
# even if the script aborts halfway under `set -e`. Without this trap, an
# openssl/security error would leave the key in /var/folders.
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cfg" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3
[dn]
CN = $CN
[v3]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
  -days 3650 -config "$TMP/cfg" 2>/dev/null
chmod 600 "$TMP/key.pem" 2>/dev/null || true   # defense in depth while it exists

# non-empty password + -legacy: macOS will not import OpenSSL 3 .p12 files with an
# empty password or newer algorithms ("MAC verification failed"). Generated at
# random on every run: it only carries the temporary .p12 until the import.
PW="$(openssl rand -hex 24)"
openssl pkcs12 -export -legacy -macalg sha1 -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$CN" -out "$TMP/id.p12" -passout pass:$PW

# -T /usr/bin/codesign: authorize ONLY codesign to use the key (no -A, which
# would grant access to every app). The first signature may ask once:
# choose "Always Allow".
security import "$TMP/id.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign

rm -rf "$TMP"

if security find-identity 2>/dev/null | grep -q "$CN"; then
  echo "Certificate created and imported: \"$CN\" ✓"
else
  echo "ERROR: identity not found after import" >&2
  exit 1
fi
