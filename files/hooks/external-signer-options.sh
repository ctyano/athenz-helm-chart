# Athenz derives the leaf AKI from the PKCS12 private key. With v1.12.52,
# a JDK EC key cannot be converted this way, and a custom issuer SKI can
# differ from that derived hash. In those cases use the signer's AKI option.
write_external_signer_options() {
    local issuer=$1 options=$2 ski public_hash
    openssl x509 -in "$issuer" -noout -text > "$work/external-issuer.txt"
    ski=$(awk '/^[[:space:]]*X509v3 Subject Key Identifier:/ {
        getline; gsub(/[[:space:]:]/, ""); print tolower($0); exit
    }' "$work/external-issuer.txt")
    public_hash=$(openssl x509 -in "$issuer" -noout -ocspid | awk '/Public key OCSP hash:/ {print tolower($NF)}')
    : > "$options"
    if grep -q 'Public Key Algorithm: id-ecPublicKey' "$work/external-issuer.txt" ||
        { [ -n "$ski" ] && [ "$ski" != "$public_hash" ]; }; then
        echo '-Dathenz.crypto.authority_key_identifier=false' > "$options"
    fi
}
