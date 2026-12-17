# Check the CA ZTS will select (the last matching key in the trust bundle).
# Put only self-signed trust anchors in the trust store so a missing parent fails.
validate_external_issuer() {
    local cert subject issuer selected='' is_root selected_is_root key=ca.private.pem
    if [ -d /external-ca ]; then key=/external-ca/tls.key; fi
    openssl pkey -in "$key" -pubout > key.pub
    rm -f external-candidate-*.crt
    awk '
        /-----BEGIN / {
            if (file || $0 !~ /^-----BEGIN CERTIFICATE-----[[:space:]]*$/) { bad=1; exit }
            file = sprintf("external-candidate-%06d.crt", ++n)
        }
        file { print > file }
        /-----END / {
            if (!file || $0 !~ /^-----END CERTIFICATE-----[[:space:]]*$/) { bad=1; exit }
            close(file); file = ""
        }
        END { if (bad || !n || file) exit 1 }
    ' ca.cert.pem || die "Invalid external CA bundle"
    : > public-chain.crt
    : > roots.crt
    : > intermediates.crt
    for cert in external-candidate-*.crt; do
        is_root=false
        openssl x509 -in "$cert" -out candidate.crt
        cat candidate.crt >> public-chain.crt
        subject=$(openssl x509 -in "$cert" -noout -subject -nameopt RFC2253)
        issuer=$(openssl x509 -in "$cert" -noout -issuer -nameopt RFC2253)
        if [ "${subject#*=}" = "${issuer#*=}" ] && \
            openssl verify -check_ss_sig -trusted "$cert" "$cert" >/dev/null 2>&1; then
            is_root=true
            cat candidate.crt >> roots.crt
        else
            cat candidate.crt >> intermediates.crt
        fi
        openssl x509 -in "$cert" -pubkey -noout > cert.pub
        if cmp -s key.pub cert.pub; then
            selected=$cert
            selected_is_root=$is_root
        fi
    done
    [ -n "$selected" ] || die "No issuer in ca.cert.pem matches the external signing key"
    # Only public certificates belong in the bundle distributed to clients.
    mv public-chain.crt ca.cert.pem
    openssl x509 -in "$selected" -out issuer.crt
    rm -f external-candidate-*.crt
    openssl x509 -in issuer.crt -noout -text > issuer.txt
    awk '/^[[:space:]]*X509v3 Basic Constraints:/ { getline; ca = /CA:TRUE/ }
         /^[[:space:]]*X509v3 Key Usage:/ { getline; prohibited = !/Certificate Sign/ }
         END { exit !(ca && !prohibited) }' issuer.txt ||
        die "The external issuer must be a CA permitted to sign certificates"
    [ -s roots.crt ] && [ -s intermediates.crt ] || die "Supply the external intermediate CA and its root CA"
    [ "$selected_is_root" = false ] || die "The external ZTS signer must be an intermediate CA"
    openssl verify -check_ss_sig -trusted roots.crt -untrusted intermediates.crt issuer.crt >/dev/null ||
        die "Cannot verify the external intermediate CA to its root"
    if [ -d /external-ca ]; then
        openssl x509 -in /external-ca/tls.crt -out supplied.crt
        cmp -s supplied.crt issuer.crt || die "External issuer certificate differs from the signing certificate in the trust bundle"
    fi
}

# Remember the validated public issuer across retries and upgrades, including
# the first upgrade of a previously provided keystore installation.
check_external_issuer() {
    local fingerprint previous
    validate_external_issuer
    fingerprint=$(openssl x509 -in issuer.crt -noout -fingerprint -sha256)
    previous=$(jq -r '.metadata.annotations["showcase.athenz.io/issuer-sha256"] // empty' state.json)
    if [ -n "$previous" ]; then
        [ "$previous" = "$fingerprint" ] || die "The external ZTS issuer changed. Migrate trust before upgrading."
        return
    fi
    jq --arg hash "$fingerprint" '{metadata: {resourceVersion: .metadata.resourceVersion,
        annotations: {"showcase.athenz.io/issuer-sha256": $hash}}}' state.json > patch.json
    kube -f -X PATCH -H 'Content-Type: application/merge-patch+json' --data-binary @patch.json "$state_url" > state.json
}
