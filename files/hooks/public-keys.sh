patch() {
    local name=$1
    shift
    write_secret patch athenz "$name" Opaque "$@"
}
patch athenz-zts-keys --rawfile zts.public.pem /public/zts.public.pem
patch athenz-cacert --rawfile ca.cert.pem /public/ca.bundle.pem --rawfile zts-ca.cert.pem /public/zts-ca.cert.pem
patch athenz-zts-certs --rawfile selfsign.ca.cert.pem /public/zts-ca.cert.pem
patch athenz-ui-keys --rawfile ui.public.pem /public/ui.public.pem
patch athenz-zms-syncer-keys --rawfile zms-syncer.public.pem /public/zms-syncer.public.pem
set --
for service in identityprovider authorizer authzenvoy authzwebhook authzproxy client; do
    set -- "$@" --rawfile "$service.public.pem" "/public/$service.public.pem"
done
patch showcase-service-keys "$@"
write_secret patch crypki crypki-keys Opaque --rawfile ca.public.key /public/ca.public.pem
