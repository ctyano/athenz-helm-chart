{{- define "athenz-showcase.image" -}}
{{- $root := index . 0 -}}
{{- $original := index . 1 -}}
{{- $last := last (splitList "/" $original) -}}
{{- $name := first (splitList ":" $last) -}}
{{- if hasKey $root.Values.images $original -}}
{{- index $root.Values.images $original -}}
{{- else if hasKey $root.Values.images $name -}}
{{- index $root.Values.images $name -}}
{{- else if hasPrefix "ghcr.io/ctyano/" $original -}}
  {{- if has $name (list "athenz-db" "athenz-cli" "athenz-zms-server" "athenz-zts-server" "athenz-ui" "athenz-zms-syncer") -}}
    {{- printf "%s%s:%s" $root.Values.registries.internal $name $root.Values.athenzImageTag -}}
  {{- else -}}
    {{- printf "%s%s:%s" $root.Values.registries.external $name (last (splitList ":" $last)) -}}
  {{- end -}}
{{- else if hasPrefix "docker.io/" $original -}}
{{- $image := trimPrefix "docker.io/" $original -}}
{{- if hasPrefix "openpolicyagent/opa:" $image -}}
  {{- $image = "openpolicyagent/opa:latest" -}}
{{- else if hasPrefix "envoyproxy/envoy:v" $image -}}
  {{- $image = regexReplaceAll "^(envoyproxy/envoy:v[0-9]+\\.[0-9]+)\\.[0-9]+$" $image "${1}-latest" -}}
{{- end -}}
{{- printf "%s/%s" (trimSuffix "/" $root.Values.registries.dockerio) $image -}}
{{- else if hasPrefix "quay.io/" $original -}}
{{- printf "%s/%s" (trimSuffix "/" $root.Values.registries.quayio) (trimPrefix "quay.io/" $original) -}}
{{- else -}}
{{- $original -}}
{{- end -}}
{{- end -}}

{{- define "athenz-showcase.walk" -}}
{{- $root := index . 0 -}}
{{- $node := index . 1 -}}
{{- if kindIs "map" $node -}}
  {{- range $key, $value := $node -}}
    {{- if and (eq $key "image") (kindIs "string" $value) -}}
      {{- $_ := set $node $key (include "athenz-showcase.image" (list $root $value)) -}}
      {{- $_ := set $node "imagePullPolicy" $root.Values.imagePullPolicy -}}
    {{- else -}}
      {{- include "athenz-showcase.walk" (list $root $value) -}}
    {{- end -}}
  {{- end -}}
{{- else if kindIs "slice" $node -}}
  {{- range $node -}}
    {{- include "athenz-showcase.walk" (list $root .) -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{- define "athenz-showcase.cliImage" -}}
{{- if .Values.hooks.cliImage -}}{{ .Values.hooks.cliImage }}{{- else -}}{{ include "athenz-showcase.image" (list . "ghcr.io/ctyano/athenz-cli:latest") }}{{- end -}}
{{- end -}}

{{- define "athenz-showcase.hookLabels" -}}
app.kubernetes.io/name: athenz-showcase
app.kubernetes.io/instance: {{ .Release.Name | quote }}
app.kubernetes.io/component: {{ .Values.phase | quote }}
{{- end -}}

{{- define "athenz-showcase.signer" -}}
{{- $signer := .Values.zts.certSigner -}}
{{- if eq $signer "keystore" -}}selfsigned
{{- else if has $signer (list "selfsigned" "external" "crypki" "vault") -}}{{ $signer }}
{{- else -}}{{ fail "zts.certSigner must be selfsigned, external, crypki, or vault (keystore is an alias for selfsigned)" }}
{{- end -}}
{{- end -}}

{{/* The old PKI release also created this account when pki.existing was true. */}}
{{- define "athenz-showcase.legacyPki" -}}
{{- $account := lookup "v1" "ServiceAccount" "athenz" "showcase-pki" -}}
{{- if $account -}}
  {{- $owner := index ($account.metadata.annotations | default dict) "meta.helm.sh/release-name" -}}
  {{- if and $owner (not (hasKey ($account.metadata.annotations | default dict) "showcase.athenz.io/core-bootstrap")) (lookup "rbac.authorization.k8s.io/v1" "Role" "athenz" (printf "%s-showcase-bootstrap" $owner)) -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{- define "athenz-showcase.coreSecrets" -}}
athenz-cacert athenz-zms-keys athenz-zms-certs athenz-zts-keys athenz-zts-certs athenz-ui-keys athenz-admin-keys
{{- end -}}
{{- define "athenz-showcase.optionalSecrets" -}}
athenz-idp-keys athenz-idp-certs athenz-zms-syncer-keys athenz-zms-syncer-certs showcase-service-keys
{{- end -}}

{{- define "athenz-showcase.crypkiTLS" -}}
{{- $tls := dict }}
{{- $server := lookup "v1" "Secret" "crypki" .Values.crypki.tls.serverSecret }}
{{- if $server }}
  {{- range $key := list "ca.crt" "server.crt" "server.key" "client.crt" "client.key" }}
    {{- $_ := set $tls $key (required (printf "missing %s in Crypki TLS Secret" $key) (index $server.data $key) | b64dec) }}
  {{- end }}
{{- else }}
  {{- $days := int (default .Values.pki.validityDays .Values.crypki.tls.validityDays) }}
  {{- $ca := genCA .Values.crypki.tls.caCommonName $days }}
  {{- $serverPair := genSignedCert "crypki" (list "127.0.0.1") .Values.crypki.tls.serverDNSNames $days $ca }}
  {{- $client := genSignedCert "crypki-client" nil nil $days $ca }}
  {{- $tls = dict "ca.crt" $ca.Cert "server.crt" $serverPair.Cert "server.key" $serverPair.Key "client.crt" $client.Cert "client.key" $client.Key }}
{{- end }}
{{- toYaml $tls -}}
{{- end -}}

{{/* A reinstalled legacy backend must preserve certificates already published by PKI. */}}
{{- define "athenz-showcase.legacyIssuers" -}}
{{- with lookup "v1" "Secret" "athenz" "showcase-pki" -}}
  {{- $signer := index (.metadata.annotations | default dict) "showcase.athenz.io/cert-signer" -}}
  {{- if and $.Release.IsInstall $signer (ne $signer $.Values.phase) -}}
    {{- fail "the selected backend differs from the existing PKI signer; migrate the issuer before installing it" -}}
  {{- end -}}
  {{- if index .data "zms.cert.pem" -}}
    {{- $bundle := required "the existing PKI is missing its issuing CA" (index .data "ca.cert.pem") | b64dec -}}
    {{- $hashes := list -}}
    {{- range regexFindAll "-----BEGIN CERTIFICATE-----[^-]+-----END CERTIFICATE-----" $bundle -1 -}}
      {{- $hashes = append $hashes (regexReplaceAll "[[:space:]]" . "" | sha256sum) -}}
    {{- end -}}
    {{- required "the existing PKI has no issuer certificates" (join " " $hashes) -}}
  {{- end -}}
{{- end -}}
{{- end -}}
