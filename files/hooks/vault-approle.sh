vault_api() {
    local path=$1
    shift
    curl -fsS --max-time 30 -H "X-Vault-Token: $VAULT_TOKEN" -H 'Content-Type: application/json' \
        "http://vault.vault.svc.cluster.local:8200/v1/$path" "$@"
}
vault_api auth/approle/role/athenz/role-id > response
jq -ej '.data.role_id | select(length > 0)' response > role_id
kube -f "$api/api/v1/namespaces/vault/secrets/$APPROLE_SECRET" > stored
if jq -e '(.data | length) > 0' stored >/dev/null; then
    jq -e --rawfile id role_id '(.data.role_id | @base64d) == $id and (.data.secret_id | length > 0)' stored >/dev/null ||
        { echo 'The Vault AppRole changed. Restore or migrate its credentials before upgrading.' >&2; exit 1; }
    jq -n --slurpfile s stored '{secret_id: ($s[0].data.secret_id | @base64d)}' > request
    vault_api auth/approle/role/athenz/secret-id/lookup --data-binary @request >/dev/null
    exit 0
fi
vault_api auth/approle/role/athenz/secret-id -d '{}' > response
jq -ej '.data.secret_id | select(length > 0)' response > secret_id
write_secret patch vault "$APPROLE_SECRET" Opaque --rawfile role_id role_id --rawfile secret_id secret_id
