#!/usr/bin/env bash
# Generate disposable credentials in the caller's private test directory.
set -euo pipefail
umask 077
cd "${1:?specify a private test directory}"
openssl req -new -x509 -newkey rsa:2048 -nodes -keyout root.key -out root.crt \
  -days 7 -subj '/CN=Test Root CA' -addext 'basicConstraints=critical,CA:TRUE,pathlen:1' \
  -addext 'keyUsage=critical,keyCertSign,cRLSign' 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -keyout issuer.key -out issuer.csr \
  -subj '/O=Athenz Test/CN=ZTS Intermediate CA' 2>/dev/null
openssl x509 -req -in issuer.csr -CA root.crt -CAkey root.key -set_serial 2 -days 5 \
  -extfile <(printf '%s\n' 'basicConstraints=critical,CA:TRUE,pathlen:0' 'keyUsage=critical,keyCertSign,cRLSign' \
    'subjectKeyIdentifier=hash' 'authorityKeyIdentifier=keyid') -out issuer.crt
