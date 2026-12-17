#!/usr/bin/env bash
# From the chart root with OpenSSL on PATH.
set -euo pipefail
issuer_script="$PWD/files/hooks/external-issuer.sh"
options_script="$PWD/files/hooks/external-signer-options.sh"
test_dir=$(mktemp -d)
trap 'rm -f "$test_dir"/*; rmdir "$test_dir"' EXIT
bash scripts/create-test-intermediate.sh "$test_dir"
cd "$test_dir"

check_bundle() {
  sh -ec 'die() { echo "$*" >&2; exit 1; }; . "$1"; validate_external_issuer' sh "$issuer_script"
}
expect_failure() {
  if check_bundle >/dev/null 2>&1; then
    echo "Unexpectedly accepted $1" >&2
    exit 1
  fi
}

cp issuer.key ca.private.pem
cat root.crt issuer.crt > ca.cert.pem
check_bundle
cat issuer.crt root.crt > ca.cert.pem
check_bundle
cat issuer.crt root.crt issuer.key > ca.cert.pem
expect_failure "private material in the public trust bundle"
cp issuer.crt ca.cert.pem
expect_failure "a missing root"
cat issuer.crt root.crt > ca.cert.pem
cp root.key ca.private.pem
expect_failure "the root private key as issuer"
openssl genrsa -out ca.private.pem 2048 2>/dev/null
expect_failure "a mismatched private key"

cp issuer.key ca.private.pem
openssl x509 -req -in issuer.csr -CA root.crt -CAkey root.key -set_serial 3 -days 1 \
  -extfile <(printf '%s\n' 'basicConstraints=critical,CA:FALSE') -out leaf.crt
cat leaf.crt root.crt > ca.cert.pem
expect_failure "an end-entity certificate"
openssl x509 -req -in issuer.csr -CA root.crt -CAkey root.key -set_serial 4 -days 1 \
  -extfile <(printf '%s\n' 'basicConstraints=critical,CA:TRUE' 'keyUsage=critical,digitalSignature') -out leaf.crt
cat leaf.crt root.crt > ca.cert.pem
expect_failure "a CA with signing disabled"

# Verify that the ZTS workaround applies only to affected issuers.
work=$test_dir
source "$options_script"
write_external_signer_options issuer.crt signer.args
[[ ! -s signer.args ]]
openssl x509 -req -in issuer.csr -CA root.crt -CAkey root.key -set_serial 5 -days 1 \
  -extfile <(printf '%s\n' 'basicConstraints=CA:TRUE' 'subjectKeyIdentifier=01:02:03:04') -out custom.crt
write_external_signer_options custom.crt signer.args
grep -qx -- '-Dathenz.crypto.authority_key_identifier=false' signer.args
openssl req -new -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj '/CN=EC Test CA' \
  -keyout ec.key -out ec.crt -days 1 2>/dev/null
write_external_signer_options ec.crt signer.args
grep -qx -- '-Dathenz.crypto.authority_key_identifier=false' signer.args
