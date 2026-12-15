names='zms zts athenz_admin ui idp zms-syncer'
for name in $names; do sign "$name"; done
store() {
    local secret=$1
    shift
    write_secret "$mode" athenz "$secret" Opaque "$@"
}
if [ "$mode" = upsert ]; then
    store vault-approle --rawfile role_id role_id --rawfile secret_id secret_id
    set -- --rawfile selfsign.ca.cert.pem ca.cert.pem
else
    set --
fi
store athenz-zts-certs --rawfile zts.cert.pem zts.cert.pem "$@"
store athenz-cacert --rawfile ca.cert.pem ca.cert.pem
store athenz-zms-certs --rawfile zms.cert.pem zms.cert.pem
store athenz-admin-keys --rawfile athenz_admin.cert.pem athenz_admin.cert.pem
store athenz-ui-keys --rawfile ui.cert.pem ui.cert.pem
store athenz-idp-certs --rawfile idp.cert.pem idp.cert.pem
store athenz-zms-syncer-certs --rawfile zms-syncer.cert.pem zms-syncer.cert.pem
set -- --rawfile ca.cert.pem ca.cert.pem
for name in $names; do set -- "$@" --rawfile "$name.cert.pem" "$name.cert.pem"; done
store showcase-pki "$@"
