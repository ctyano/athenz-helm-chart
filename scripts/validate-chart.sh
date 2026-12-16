#!/usr/bin/env bash
set -euo pipefail

for phase in pki crypki vault core identityprovider workloads oauth2 rustfs syncer; do
  helm lint . --strict --set "phase=$phase"
done
helm lint . --strict --set phase=core --set zts.certSigner=crypki
helm lint . --strict --set phase=core --set zts.certSigner=vault
helm lint . --strict --set phase=core --set zts.changeLogStore=s3

for phase in core crypki workloads; do
  helm template check . --set "phase=$phase" --show-only templates/resources.yaml |
    yq -o=json -I=0 'select(.kind == "Deployment")' |
    jq -se '
      [.[] | .spec.template.spec as $pod |
        $pod.containers[] | select(.name == "athenz-cli") |
        [.volumeMounts[]?.name] as $mounts |
        [$pod.volumes[] | select(.name as $name | $mounts | index($name)) | .secret.secretName // empty]
      ] | length > 0 and all(.[]; all(.[]; . != "athenz-admin-keys" and . != "crypki-keys"))'
done
