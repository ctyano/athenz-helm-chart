attempt=0
until curl -fs -o /dev/null --max-time 5 -H "X-Vault-Token: $VAULT_TOKEN" \
    http://vault.vault.svc.cluster.local:8200/v1/auth/approle/role/athenz/role-id; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 60 ]; then echo 'Vault AppRole bootstrap did not finish' >&2; exit 1; fi
    sleep 2
done
