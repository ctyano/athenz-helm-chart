#!/usr/bin/env bash
set -euo pipefail

for phase in pki crypki vault core identityprovider workloads oauth2 rustfs syncer; do
  helm lint . --strict --set "phase=$phase"
  helm template "athenz-$phase" . --set "phase=$phase" |
    yq -o=json -I=0 '.' | jq -se '
      [.[] | select(.kind) | .. | objects |
        (.name?, .secretName?, .serviceAccountName?, .resourceNames[]?) | strings] |
      length > 0 and all(.[]; contains("showcase") | not)'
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
        [$pod.volumes[] | select(.name as $name | $mounts | index($name)) | .secret // empty]
      ] | length > 0 and all(.[]; all(.[]; .secretName != "athenz-admin-keys" and (.secretName != "crypki-keys" or [.items[]?.key] == ["ca.crt"])))'
done

for signer in keystore crypki vault; do
  helm template check . --set phase=pki --set "zts.certSigner=$signer" |
    yq -o=json -I=0 'select(.kind == "Secret")' |
    jq -se --arg signer "$signer" '
      def secret($n): first(.[] | select(.metadata.name == $n));
      (secret("athenz-pki").data | has("ca.private.pem")) == ($signer == "keystore") and
      (secret("athenz-zts-keys").stringData | has("ca.private.pem")) == ($signer == "keystore") and
      (any(.[]; .metadata.name == "crypki-keys")) == ($signer == "crypki") and
      (if $signer == "crypki" then
        (secret("crypki-keys").stringData | (has("ca.key") | not) and .["server.key"] != .["client.key"])
       else true end)'
  helm template check . --set phase=core --set "zts.certSigner=$signer" |
    yq -o=json -I=0 'select(.kind == "Deployment" and .metadata.name == "athenz-zts-server")' |
    jq -e --arg signer "$signer" '
      [.spec.template.spec.volumes[].secret.items[]?.key] |
      (index("ca.private.pem") != null) == ($signer == "keystore") and index("crypki.private.pem") == null'
done

for signer in selfsigned keystore external crypki vault; do
  helm lint . --strict --set phase=core --set "zts.certSigner=$signer"
  helm template check . --set phase=core --set "zts.certSigner=$signer" |
    yq -o=json -I=0 '.' | jq -se --arg signer "$signer" '
      any(.[]; .kind == "Job" and .metadata.annotations["helm.sh/hook"] == null and
        any(.spec.template.spec.containers[0].env[]; .name == "SIGNER" and
          .value == (if $signer == "keystore" then "selfsigned" else $signer end))) and
      any(.[]; .kind == "Namespace" and .metadata.name == "athenz" and .metadata.annotations["helm.sh/resource-policy"] == "keep") and
      all(.[] | select(.kind == "Secret"); .data == null and .stringData == null) and
      ([.[] | select(.kind == "Deployment") | select(.metadata.name | IN("athenz-ui","athenz-zms-server","athenz-zts-server")) |
        any(.spec.template.spec.volumes[]; .secret.secretName == "athenz-core-pki" and .secret.items[0].key == "ready")] == [true,true,true])'
done
for phase in crypki vault; do
  helm template check . --set "phase=$phase" | yq -o=json -I=0 '.' | jq -se --arg phase "$phase" '
    all(.[]; .metadata.namespace != "athenz") and
    any(.[]; .kind == "RoleBinding" and .metadata.namespace == $phase and any(.subjects[]; .name == "athenz-core-pki" and .namespace == "athenz"))'
done
helm template check . --set phase=core --set pki.existing=true --set namespaces.create=false |
  yq -o=json -I=0 '.' | jq -se '
    [.[] | select(.kind == "Secret") | .metadata.name] == ["athenz-core-pki"] and
    all(.[]; .kind != "Namespace")'

# External with no dedicated issuer consumes only supplied Secrets. A named
# issuer supplies the key directly to ZTS and never belongs to the release.
for issuer_secret in '' test-issuer; do
  helm template check . --set phase=core --set zts.certSigner=external --set-string "zts.externalSignerSecret=$issuer_secret" |
    yq -o=json -I=0 '.' | jq -se --arg issuer "$issuer_secret" '
      [.[] | select(.kind == "Secret") | .metadata.name] as $secrets |
      first(.[] | select(.kind == "Deployment" and .metadata.name == "athenz-zts-server") |
        .spec.template.spec.volumes[] | select(.name == "athenz-zts-keys")) as $keys |
      if $issuer == "" then $secrets == ["athenz-core-pki"] and any($keys.secret.items[]; .key == "ca.private.pem")
      else ($secrets | index($issuer) == null and index("athenz-zts-keys") != null) and
        any($keys.projected.sources[].secret; .name == $issuer and .items == [{"key":"tls.key","path":"ca.private.pem"}]) and
        all(.[] | select(.kind == "Role") | .rules[] | select(.verbs | index("patch")); (.resourceNames | index($issuer)) == null) and
        any(.[] | select(.kind == "Job") | .spec.template.spec.volumes[]; .secret.secretName == $issuer)
      end'
done
helm template check . --set phase=core --set zts.certSigner=external --set-string 'zts.properties.athenz\.crypto\.authority_key_identifier=true' |
  yq -o=json -I=0 'select(.kind == "Deployment" and .metadata.name == "athenz-zts-server")' |
  jq -e '.spec.template.spec.containers[0].env |
    any(.[]; .name == "ATHENZ__CRYPTO__AUTHORITY_KEY_IDENTIFIER" and .value == "true") and
    all(.[] | select(.name == "JAVA_OPTS"); (.value | contains("external-signer.args") | not))'
bash scripts/test-external-issuer.sh
