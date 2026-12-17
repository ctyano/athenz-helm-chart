# This Job is the only writer of core-managed PKI. Stage new material in one
# Secret before publishing it across volumes, then erase the staging copy.
state_url="$api/api/v1/namespaces/athenz/secrets/$PKI_STATE_SECRET"
leaves="zms zts ui athenz_admin idp zms-syncer"
services="identityprovider authorizer authzenvoy authzwebhook authzproxy client"
core_leaves="zms zts ui athenz_admin"

die() { echo "$*" >&2; exit 1; }

read_files() {
    local namespace=$1 name=$2 key
    shift 2
    kube -f "$api/api/v1/namespaces/$namespace/secrets/$name" > secret.json
    for key do
        jq -ej --arg key "$key" '.data[$key] | select(type == "string" and length > 0) | @base64d' secret.json > "$key" ||
            die "Missing $namespace/$name entry $key"
    done
}

# Persist the current batch only if another Job has not advanced the state.
checkpoint() {
    local file
    set -- --arg version "$(jq -r .metadata.resourceVersion state.json)"
    for file in *.pem; do set -- "$@" --rawfile "$file" "$file"; done
    jq -n "$@" '{metadata: {resourceVersion: $version}, stringData: ($ARGS.named | del(.version))}' > patch.json
    kube -f -X PATCH -H 'Content-Type: application/merge-patch+json' --data-binary @patch.json "$state_url" > state.json
}

sync_files() {
    local name=$1 key keys
    shift
    if [ "$action" = read ]; then
        read_files athenz "$name" "$@"
    else
        keys="$*"
        set --
        for key in $keys; do set -- "$@" --rawfile "$key" "$key"; done
        write_secret patch athenz "$name" Opaque "$@"
    fi
}

service_files() {
    sync_files athenz-cacert ca.cert.pem
    sync_files athenz-zms-keys zms.private.pem
    sync_files athenz-zms-certs zms.cert.pem
    if [ "$SIGNER" = selfsigned ] || { [ "$SIGNER" = external ] && [ ! -d /external-ca ]; }; then
        sync_files athenz-zts-keys zts.private.pem zts.public.pem ca.private.pem
    else
        sync_files athenz-zts-keys zts.private.pem zts.public.pem
    fi
    sync_files athenz-zts-certs zts.cert.pem
    sync_files athenz-ui-keys ui.private.pem ui.public.pem ui.cert.pem
    sync_files athenz-admin-keys athenz_admin.private.pem athenz_admin.cert.pem
    if [ "$MODE" = managed ]; then
        sync_files athenz-idp-keys idp.private.pem
        sync_files athenz-idp-certs idp.cert.pem
        sync_files athenz-zms-syncer-keys zms-syncer.private.pem zms-syncer.public.pem
        sync_files athenz-zms-syncer-certs zms-syncer.cert.pem
        set --
        for service in $services; do set -- "$@" "$service.private.pem" "$service.public.pem"; done
        sync_files "$SERVICE_KEYS_SECRET" "$@"
    fi
}

identity() {
    cn=$1
    sans=DNS:localhost,IP:127.0.0.1
    eku=serverAuth,clientAuth
    case "$1" in
        zms|zts) cn=sys.auth.$1; sans="$sans,DNS:athenz-$1-server,DNS:athenz-$1-server.athenz" ;;
        ui) cn=sys.auth.webui; sans="$sans,DNS:athenz-ui,DNS:athenz-ui.athenz" ;;
        athenz_admin) cn=user.athenz_admin ;;
        agentgateway) cn=agentgateway.athenz; sans=DNS:agentgateway.athenz; eku=serverAuth ;;
        idp) sans="$sans,DNS:oauth2,DNS:oauth2.athenz" ;;
        zms-syncer) cn=sys.auth.zms-syncer; eku=clientAuth ;;
    esac
}

validate_material() {
    local name names="$core_leaves"
    if [ "$MODE" = managed ]; then names=$leaves; fi
    for name in $names; do
        openssl verify -CAfile ca.cert.pem "$name.cert.pem" >/dev/null
        openssl x509 -in "$name.cert.pem" -pubkey -noout > cert.pub
        openssl pkey -in "$name.private.pem" -pubout > key.pub
        cmp -s key.pub cert.pub || die "Certificate and private key differ for $name"
        if [ -f "$name.public.pem" ]; then
            openssl pkey -pubin -in "$name.public.pem" -pubout > stored.pub
            cmp -s key.pub stored.pub || die "Public key differs for $name"
        fi
        case "$name" in
            zms|zts) host="athenz-$name-server.athenz" ;;
            ui) host=athenz-ui.athenz ;;
            *) continue ;;
        esac
        openssl verify -CAfile ca.cert.pem -verify_hostname "$host" "$name.cert.pem" >/dev/null
    done
    if [ "$MODE" = managed ]; then
        for name in $services; do
            openssl pkey -in "$name.private.pem" -pubout > key.pub
            cmp -s key.pub "$name.public.pem" || die "Public key differs for $name"
        done
    fi
    if [ "$SIGNER" = selfsigned ]; then
        openssl pkey -in ca.private.pem -pubout > key.pub
        # External bundles may contain several issuers, in either order.
        awk '/^-----BEGIN CERTIFICATE-----/{f="issuer-" ++n ".crt"} f{print > f} /^-----END CERTIFICATE-----/{close(f);f=""}' ca.cert.pem
        for issuer in issuer-*.crt; do
            openssl x509 -in "$issuer" -pubkey -noout > cert.pub
            if cmp -s cert.pub key.pub; then return; fi
        done
        die "No certificate in the CA bundle matches the ZTS signing key"
    fi
}

crypki_api() {
    curl -fsS --max-time 30 --cacert ca.crt --cert client.crt --key client.key \
        https://crypki-softhsm.crypki/v3/sig/x509-cert/keys/x509-key "$@"
}
vault_api() {
    local path=$1
    shift
    curl -fsS --max-time 30 -H "X-Vault-Token: ${vault_token:-}" -H 'Content-Type: application/json' \
        "http://vault.vault.svc.cluster.local:8200/v1/$path" "$@"
}
connect_signer() {
    local namespace=$SIGNER
    if [ "$MODE" = provided ] || { [ "$SIGNER" = crypki ] && [ "$EXISTING_TRANSPORT" = true ]; }; then namespace=athenz; fi
    case "$SIGNER" in
        crypki)
            read_files "$namespace" "$CONNECTION_SECRET" ca.crt client.crt client.key
            crypki_api > response
            jq -ej '.cert | select(length > 0)' response > backend.crt ;;
        vault)
            read_files "$namespace" "$CONNECTION_SECRET" role_id secret_id
            jq -n --rawfile role_id role_id --rawfile secret_id secret_id '$ARGS.named' > request
            vault_api auth/approle/login --data-binary @request > response
            trap 'if [ -n "${vault_token:-}" ]; then vault_api auth/token/revoke-self -d "{}" >/dev/null || :; fi; cleanup_work' EXIT
            vault_token=$(jq -er '.auth.client_token | select(length > 0)' response)
            vault_api pki/ca/pem > backend.crt ;;
    esac
}
check_issuer() {
    case "$SIGNER" in
        selfsigned) return ;;
        external) check_external_issuer; return ;;
    esac
    if [ "$MODE" = provided ]; then
        openssl verify -partial_chain -CAfile ca.cert.pem backend.crt >/dev/null
    else
        openssl x509 -in backend.crt -outform DER > actual.der
        openssl x509 -in ca.cert.pem -outform DER > expected.der
        cmp -s actual.der expected.der || die "Signing CA changed. Migrate trust before replacing certificates."
    fi
}

issue_leaf() {
    local name=$1
    identity "$name"
    printf '%s\n' "subjectAltName=$sans" "basicConstraints=CA:FALSE" \
        "keyUsage=nonRepudiation,digitalSignature,keyEncipherment" "extendedKeyUsage=$eku" > extensions
    openssl req -new -key "$name.private.pem" -subj "/CN=$cn" -out request.csr \
        -addext "subjectAltName=$sans" -addext "basicConstraints=CA:FALSE" \
        -addext "keyUsage=nonRepudiation,digitalSignature,keyEncipherment" -addext "extendedKeyUsage=$eku"
    case "$SIGNER" in
        selfsigned|external)
            local cert=ca.cert.pem key=ca.private.pem
            if [ "$SIGNER" = external ]; then cert=issuer.crt; key=/external-ca/tls.key; fi
            openssl x509 -req -in request.csr -CA "$cert" -CAkey "$key" \
                -set_serial "0x$(openssl rand -hex 16)" -days "$VALIDITY_DAYS" -extfile extensions -out "$name.cert.pem"
            if [ "$SIGNER" = external ]; then cat intermediates.crt >> "$name.cert.pem"; fi ;;
        crypki)
            jq -n --rawfile csr request.csr '{csr: $csr, key_meta: {identifier: "athenz"}, validity: 2592000}' > request
            crypki_api -H 'Content-Type: application/json' --data-binary @request > response
            jq -ej '.cert | select(length > 0)' response > "$name.cert.pem" ;;
        vault)
            jq -n --rawfile csr request.csr '{csr: $csr, ttl: "720h"}' > request
            vault_api pki/sign/athenz --data-binary @request > response
            jq -ej '.data.certificate | select(length > 0)' response > "$name.cert.pem" ;;
    esac
}

# Optional material can be added after the core PKI checkpoint is complete.
# Only the PKI Job needs the issuer. The gateway receives the leaf and CA bundle.
gateway_credentials() {
    [ "$AGENTGATEWAY" = true ] || return 0
    local name field
    for name in agentgateway-session agentgateway-mcp-user; do
        field=key
        if [ "$name" = agentgateway-mcp-user ]; then field=password; fi
        kube -f "$api/api/v1/namespaces/athenz/secrets/$name" > secret.json
        if ! jq -e --arg k "$field" '.data[$k] | length > 0' secret.json >/dev/null; then
            [ "$MODE" = managed ] || die "Missing $name entry $field"
            openssl rand -hex 32 > random
            tr -d '\n' < random > value
            write_secret patch athenz "$name" Opaque --rawfile "$field" value
        fi
    done
    kube -f "$api/api/v1/namespaces/athenz/secrets/agentgateway-tls" > secret.json
    if jq -e '(.data | length) > 0' secret.json >/dev/null; then
        read_files athenz agentgateway-tls tls.crt tls.key
        openssl x509 -in tls.crt -pubkey -noout > cert.pub
        openssl pkey -in tls.key -pubout > key.pub
        cmp -s key.pub cert.pub || die "Certificate and private key differ for agentgateway"
        if openssl verify -CAfile ca.cert.pem -purpose sslserver -verify_hostname agentgateway.athenz tls.crt >/dev/null; then
            return 0
        fi
    fi
    [ "$MODE" = managed ] || die "Supply a valid agentgateway-tls Secret"
    openssl genrsa -out agentgateway.private.pem 2048
    issue_leaf agentgateway
    openssl verify -CAfile ca.cert.pem -purpose sslserver -verify_hostname agentgateway.athenz agentgateway.cert.pem >/dev/null
    write_secret patch athenz agentgateway-tls Opaque --rawfile tls.crt agentgateway.cert.pem --rawfile tls.key agentgateway.private.pem
}

kube -f "$state_url" > state.json
connect_signer
ready=$(jq -r '.data.ready // empty' state.json)
if [ "$MODE" = provided ] || [ -n "$ready" ]; then
    action=read
    service_files
    validate_material
    check_issuer
    if [ -n "$ready" ]; then
        if [ "$MODE" = managed ] && [ -n "$CONNECTION_SECRET" ]; then
            # The ZTS client must still have the credentials validated above.
            case "$SIGNER" in vault) set -- role_id secret_id ;; crypki) set -- ca.crt client.crt client.key ;; esac
            for key do cp "$key" "$key.expected"; done
            read_files athenz "$CONNECTION_SECRET" "$@"
            for key do cmp -s "$key" "$key.expected" || die "Migrate changed $SIGNER client credentials"; done
        fi
        gateway_credentials
        exit 0
    fi
else
    if jq -e '.data["zms.private.pem"]' state.json >/dev/null; then
        for file in $(jq -r '.data | keys[] | select(test("^[a-z0-9_-]+[.](private|public|cert)[.]pem$"))' state.json); do
            jq -j --arg file "$file" '.data[$file] | @base64d' state.json > "$file"
        done
    else
        # Refuse to replace published identities if a checkpoint was lost.
        for target in athenz-cacert athenz-zms-keys athenz-zts-keys athenz-ui-keys athenz-admin-keys \
                athenz-zms-certs athenz-zts-certs athenz-idp-keys athenz-idp-certs \
                athenz-zms-syncer-keys athenz-zms-syncer-certs "$SERVICE_KEYS_SECRET"; do
            kube -f "$api/api/v1/namespaces/athenz/secrets/$target" > secret.json
            jq -e '(.data | length) == 0' secret.json >/dev/null || die "Existing $target without a PKI checkpoint"
        done
        if [ "$SIGNER" = selfsigned ]; then
            openssl genrsa -out ca.private.pem 2048
            openssl req -new -x509 -key ca.private.pem -subj "/CN=$CA_NAME" -days "$VALIDITY_DAYS" \
                -addext 'subjectKeyIdentifier=hash' -addext 'basicConstraints=critical,CA:TRUE' \
                -addext 'keyUsage=critical,keyCertSign,cRLSign' -out ca.cert.pem
        elif [ "$SIGNER" = external ]; then
            { cat /external-ca/tls.crt; printf '\n'; cat /external-ca/ca.crt; } > ca.cert.pem
            check_external_issuer
        else
            cp backend.crt ca.cert.pem
        fi
        # Match the previous chart's key sizes for locally and externally signed leaves.
        leaf_bits=4096
        if [ "$SIGNER" = selfsigned ]; then leaf_bits=2048; fi
        for name in $leaves; do openssl genrsa -out "$name.private.pem" "$leaf_bits"; done
        for name in $services; do openssl genrsa -out "$name.private.pem" 4096; done
        for name in zts ui zms-syncer $services; do openssl pkey -in "$name.private.pem" -pubout -out "$name.public.pem"; done
        checkpoint
    fi
    check_issuer
    if [ ! -s zms.cert.pem ]; then
        for name in $leaves; do issue_leaf "$name"; done
        validate_material
        checkpoint
    else
        validate_material
    fi
    action=publish
    service_files
    case "$SIGNER" in
        crypki) if [ "$EXISTING_TRANSPORT" != true ]; then sync_files "$CONNECTION_SECRET" ca.crt client.crt client.key; fi ;;
        vault) sync_files "$CONNECTION_SECRET" role_id secret_id ;;
    esac
fi
gateway_credentials
# A single patch releases the Pod volume gate and removes staged private keys.
jq -n --arg version "$(jq -r .metadata.resourceVersion state.json)" \
    '[{op:"test",path:"/metadata/resourceVersion",value:$version},{op:"add",path:"/data",value:{ready:("true"|@base64)}}]' > patch.json
kube -f -o /dev/null -X PATCH -H 'Content-Type: application/json-patch+json' --data-binary @patch.json "$state_url"
