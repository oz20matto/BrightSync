#!/bin/zsh
# Crea un certificato di code-signing self-signed STABILE nel portachiavi
# "login", così il permesso Accessibilità concesso a BrightSync resta valido
# anche dopo le ricompilazioni (la firma non cambia identità).
# Da lanciare una volta sola.
set -e
CN="BrightSync Self-Signed"
KC="$HOME/Library/Keychains/login.keychain-db"

if security find-identity 2>/dev/null | grep -q "$CN"; then
  echo "Identità già presente: \"$CN\""
  exit 0
fi

TMP=$(mktemp -d)
# Pulisci SEMPRE la dir temporanea (contiene key.pem, la chiave privata di firma)
# anche se lo script aborta a metà sotto `set -e`. Senza questo trap, un errore in
# openssl/security lascerebbe la chiave in /var/folders.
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
chmod 600 "$TMP/key.pem" 2>/dev/null || true   # difesa in profondità finché esiste

# password non vuota + -legacy: macOS non importa i .p12 di OpenSSL 3 con password
# vuota o algoritmi nuovi ("MAC verification failed"). Generata a caso a ogni
# esecuzione: serve solo a trasportare il .p12 temporaneo fino all'import.
PW="$(openssl rand -hex 24)"
openssl pkcs12 -export -legacy -macalg sha1 -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$CN" -out "$TMP/id.p12" -passout pass:$PW

# -T /usr/bin/codesign: autorizza SOLO codesign a usare la chiave (no -A, che
# darebbe accesso a qualsiasi app). La prima firma può chiedere conferma una
# volta: scegli "Consenti sempre".
security import "$TMP/id.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign

rm -rf "$TMP"

if security find-identity 2>/dev/null | grep -q "$CN"; then
  echo "Certificato creato e importato: \"$CN\" ✓"
else
  echo "ERRORE: identità non trovata dopo l'import" >&2
  exit 1
fi
