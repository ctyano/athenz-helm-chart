#!/bin/sh
set -eu

for phase in pki crypki vault core identityprovider workloads oauth2 rustfs syncer; do
  helm lint . --strict --set "phase=$phase"
done
helm lint . --strict --set phase=core --set zts.certSigner=crypki
helm lint . --strict --set phase=core --set zts.certSigner=vault
helm lint . --strict --set phase=core --set zts.changeLogStore=s3
