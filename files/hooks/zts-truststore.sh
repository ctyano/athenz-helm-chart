# keytool imports one trusted certificate per alias, even for a PEM bundle.
set -eu
work=$(mktemp -d)
trap 'rm -f "$work"/*; rmdir "$work"' EXIT
awk -v dir="$work" '
    /^-----BEGIN CERTIFICATE-----/ { file = dir "/" ++count ".pem" }
    file { print > file }
    /^-----END CERTIFICATE-----/ { close(file); file = "" }
    END { if (!count || file) exit 1 }
' /ca/ca-certificates.crt

openssl pkey -in /signer/ca.private.pem -pubout -out "$work/signer.pub"
index=1
signer_cert=
while [ -f "$work/$index.pem" ]; do
    cert="$work/$index.pem"
    # Chart-generated bundles put the ZTS issuer after the initial CA with the same key.
    openssl x509 -in "$cert" -pubkey -noout > "$work/cert.pub"
    if cmp -s "$work/signer.pub" "$work/cert.pub"; then signer_cert=$cert; fi
    alias="ssl_trust_store_$index"
    # The ZTS entrypoint checks this exact alias before importing its default CA.
    if [ "$index" = 1 ]; then alias=ssl_trust_store; fi
    keytool -importcert -noprompt -file "$cert" -alias "$alias" \
        -keystore "$work/truststore" -storepass athenz
    index=$((index + 1))
done
if [ -z "$signer_cert" ]; then
    echo 'ca.cert.pem must include the CA certificate matching ca.private.pem' >&2
    exit 1
fi
cp "$signer_cert" /truststore/ca.cert.pem
cp "$work/truststore" /truststore/zts_truststore.jks
