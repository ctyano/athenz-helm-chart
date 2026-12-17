# On a legacy reinstall only the original backend can serve the existing clients.
if [ -n "$EXISTING_ISSUERS" ]; then
    digest=$(tr -d '[:space:]' < ca.cert.pem | sha256sum)
    for expected in $EXISTING_ISSUERS; do
        if [ "${digest%% *}" = "$expected" ]; then exit 0; fi
    done
    echo 'The signing CA changed. Restore the issuer or migrate trust before signing.' >&2
    exit 1
fi
names='zms zts athenz_admin ui idp zms-syncer'
for name in $names; do sign "$name"; done
store() {
    local secret=$1
    shift
    write_secret "$mode" athenz "$secret" Opaque "$@"
}
if [ "$mode" = upsert ]; then
    fetch_approle
    store "$VAULT_APPROLE_SECRET_NAME" --rawfile role_id role_id --rawfile secret_id secret_id
fi
store athenz-zts-certs --rawfile zts.cert.pem zts.cert.pem
store athenz-cacert --rawfile ca.cert.pem ca.cert.pem
store athenz-zms-certs --rawfile zms.cert.pem zms.cert.pem
store athenz-admin-keys --rawfile athenz_admin.cert.pem athenz_admin.cert.pem
store athenz-ui-keys --rawfile ui.cert.pem ui.cert.pem
store athenz-idp-certs --rawfile idp.cert.pem idp.cert.pem
store athenz-zms-syncer-certs --rawfile zms-syncer.cert.pem zms-syncer.cert.pem
set -- --rawfile ca.cert.pem ca.cert.pem
for name in $names; do set -- "$@" --rawfile "$name.cert.pem" "$name.cert.pem"; done
store "$PKI_STATE_SECRET" "$@"
