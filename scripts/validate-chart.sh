#!/usr/bin/env bash
set -euo pipefail

for phase in pki crypki vault core identityprovider workloads oauth2 agentgateway rustfs syncer; do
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

# Core owns the OAuth provider and credentials. Gateway is an optional consumer.
helm lint . --strict --set phase=core --set agentgateway.enabled=true
for enabled in false true; do
  helm template athenz-core . --set phase=core --set "agentgateway.enabled=$enabled" |
    yq -o=json -I=0 '.' | jq -se --argjson enabled "$enabled" '
      first(.[] | select(.kind == "Deployment" and .metadata.name == "athenz-zts-server") | .spec.template.spec) as $pod |
      ([.[] | select(.kind == "Secret" and (.metadata.name | startswith("agentgateway-"))) | .metadata.name] | sort) ==
        (if $enabled then ["agentgateway-mcp-user","agentgateway-session","agentgateway-tls"] else [] end) and
      (any(.[]; .kind == "ConfigMap" and .metadata.name == "agentgateway-zts-oauth-provider" and
        (.data["oauth-provider.json"] | fromjson | .[0].issuerUri | endswith("/mcpdemo"))) == $enabled) and
      (any($pod.volumes[]; .configMap.name == "agentgateway-zts-oauth-provider") == $enabled) and
      (any($pod.containers[0].env[]; .name == "ATHENZ__AUTH__TOKEN_EXCHANGE__EMAIL__DOMAIN" and .value == "mcpdemo") == $enabled) and
      (any($pod.containers[0].env[]; .name == "ATHENZ__ZTS__OAUTH_PROVIDER_CONFIG_FILE" and (.value | endswith("/oauth-provider.json"))) == $enabled)'
done

for standalone in true false; do
  helm template athenz-agentgateway . --set phase=agentgateway --set "agentgateway.installKeycloak=$standalone" |
    yq -o=json -I=0 '.' | jq -se --argjson standalone "$standalone" '
      first(.[] | select(.kind == "Deployment" and .metadata.name == "agentgateway") | .spec.template) as $gateway |
      any(.[]; .kind == "Service" and .metadata.name == "agentgateway" and .spec.selector == $gateway.metadata.labels) and
      (any(.[]; .kind == "Namespace" and .metadata.name == "keycloak") == $standalone) and
      (any(.[]; .kind == "StatefulSet" and .metadata.name == "keycloakx") == $standalone) and
      all(.[]; .metadata.name != "agentgateway-zts-oauth-provider") and
      any(.[]; .kind == "ConfigMap" and .metadata.name == "agentgateway-realm" and
        (.data["mcpdemo-realm.json"] | fromjson | .realm == "mcpdemo" and all(.users[]; .credentials == null))) and
      ([.[] | select(.kind == "Job") | .metadata.annotations["helm.sh/hook"]] | sort) ==
        ["post-install,post-upgrade","pre-install,pre-upgrade","test"] and
      ($gateway.spec.automountServiceAccountToken == false) and
      any($gateway.spec.initContainers[]; .name == "zts-jwks") and
      any($gateway.spec.containers[]; .name == "gateway" and .env[].valueFrom.secretKeyRef.name == "agentgateway-session") and
      ([$gateway.spec.volumes[].secret.secretName | strings] | sort) == ["agentgateway-tls","athenz-cacert"]'
done

helm template athenz-core . --set phase=core,agentgateway.enabled=true,pki.existing=true |
  yq -o=json -I=0 '.' | jq -se '
    [.[] | select(.kind == "Secret") | .metadata.name] == ["athenz-core-pki"] and
    all(.[] | select(.kind == "Role") | .rules[] | select(.verbs | index("patch"));
      all(.resourceNames[]?; startswith("agentgateway-") | not))'

helm template athenz-agentgateway . --set phase=agentgateway --set registries.agentgateway=mirror.example/gateway \
    --set registries.dockerio=mirror.example/docker --set images.playwright=mirror.example/playwright:pinned |
  yq -o=json -I=0 'select(.kind == "Deployment" and .metadata.name == "agentgateway")' |
  jq -e '.spec.template.spec.containers | any(.[]; .image == "mirror.example/gateway/agentgateway:latest") and
    any(.[]; .image == "mirror.example/docker/openpolicyagent/opa:latest-envoy-static") and
    any(.[]; .image == "mirror.example/playwright:pinned")'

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
