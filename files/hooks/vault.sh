vault() {
    local path=$1
    shift
    curl -fsS --max-time 30 -H "X-Vault-Token: $VAULT_TOKEN" -H 'Content-Type: application/json' \
        "http://vault.vault.svc.cluster.local:8200/v1/$path" "$@"
}
vault pki/ca/pem > ca.cert.pem
fetch_approle() {
    vault auth/approle/role/athenz/role-id > response
    jq -ej '.data.role_id | strings | select(length > 0)' response > role_id
    vault auth/approle/role/athenz/secret-id -d '{}' > response
    jq -ej '.data.secret_id | strings | select(length > 0)' response > secret_id
}
sign() {
    jq -n --rawfile csr "/csr/$1.csr.pem" '{csr: $csr, ttl: "720h"}' > request
    vault pki/sign/athenz --data-binary @request > response
    jq -ej '.data.certificate | strings | select(length > 0)' response > "$1.cert.pem"
}
mode=upsert
