#!/bin/bash
# One local signing identity per Mac. No system trust changes are needed.
set -euo pipefail
umask 077
name="Audio Notifications Local Code Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
pin="$HOME/Library/Application Support/Audio Notifications/signing-identity"

if [[ -e "$pin" ]]; then
    echo "A signing identity is already configured in $pin. Keeping it unchanged."
    exit 0
fi
if /usr/bin/security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo "Existing certificate found. Restore its fingerprint in $pin instead of replacing it." >&2
    exit 1
fi

mkdir -p "$(dirname "$pin")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/openssl.cnf" <<EOF
[req]
prompt = no
distinguished_name = subject
x509_extensions = extensions
[subject]
CN = $name
[extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

/usr/bin/openssl req -new -x509 -newkey rsa:3072 -sha256 -days 3650 -nodes \
    -config "$work/openssl.cnf" -keyout "$work/key.pem" -out "$work/cert.pem"
fingerprint=$(/usr/bin/openssl x509 -in "$work/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
[[ "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]]

# Import only into the login keychain. Restrict signing to codesign and make the key non-exportable.
cat "$work/key.pem" "$work/cert.pem" > "$work/identity.pem"
/usr/bin/security import "$work/identity.pem" -k "$keychain" -f pemseq -x -T /usr/bin/codesign
/usr/bin/security find-identity -p codesigning "$keychain" | grep -F "$fingerprint" >/dev/null
(set -C; printf '%s\n' "$fingerprint" > "$pin")
echo "Saved the public certificate fingerprint in $pin"
