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

for cert in "$work"/*.pem; do
    index=${cert##*/}
    alias="ssl_trust_store_${index%.pem}"
    # The ZTS entrypoint checks this exact alias before importing its default CA.
    if [ "$index" = 1.pem ]; then alias=ssl_trust_store; fi
    keytool -importcert -noprompt -file "$cert" -alias "$alias" \
        -keystore "$work/truststore" -storepass athenz
done
cp "$work/truststore" /truststore/zts_truststore.jks
