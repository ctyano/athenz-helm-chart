crypki() {
    curl -fsS --max-time 30 --cacert /client/ca.crt --cert /client/client.crt --key /client/client.key \
        'https://crypki-softhsm.crypki/v3/sig/x509-cert/keys/x509-key' "$@"
}
crypki > response
jq -ej '.cert | strings | select(length > 0)' response > ca.cert.pem
sign() {
    jq -n --rawfile csr "/csr/$1.csr.pem" '{csr: $csr, key_meta: {identifier: "athenz"}, validity: 2592000}' > request
    crypki -H 'Content-Type: application/json' --data-binary @request > response
    jq -ej '.cert | strings | select(length > 0)' response > "$1.cert.pem"
}
mode=patch
