{{- define "athenz-distribution.image" -}}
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
{{- if and (hasPrefix "openpolicyagent/opa:" $image) (ne $root.Values.phase "agentgateway") -}}
  {{- $image = "openpolicyagent/opa:latest" -}}
{{- else if hasPrefix "envoyproxy/envoy:v" $image -}}
  {{- $image = regexReplaceAll "^(envoyproxy/envoy:v[0-9]+\\.[0-9]+)\\.[0-9]+$" $image "${1}-latest" -}}
{{- end -}}
{{- printf "%s/%s" (trimSuffix "/" $root.Values.registries.dockerio) $image -}}
{{- else if hasPrefix "cr.agentgateway.dev/" $original -}}
{{- printf "%s/%s" (trimSuffix "/" $root.Values.registries.agentgateway) (trimPrefix "cr.agentgateway.dev/" $original) -}}
{{- else if hasPrefix "quay.io/" $original -}}
{{- printf "%s/%s" (trimSuffix "/" $root.Values.registries.quayio) (trimPrefix "quay.io/" $original) -}}
{{- else -}}
{{- $original -}}
{{- end -}}
{{- end -}}

{{- define "athenz-distribution.walk" -}}
{{- $root := index . 0 -}}
{{- $node := index . 1 -}}
{{- if kindIs "map" $node -}}
  {{- range $key, $value := $node -}}
    {{- if and (eq $key "image") (kindIs "string" $value) -}}
      {{- $_ := set $node $key (include "athenz-distribution.image" (list $root $value)) -}}
      {{- $_ := set $node "imagePullPolicy" $root.Values.imagePullPolicy -}}
    {{- else -}}
      {{- include "athenz-distribution.walk" (list $root $value) -}}
    {{- end -}}
  {{- end -}}
{{- else if kindIs "slice" $node -}}
  {{- range $node -}}
    {{- include "athenz-distribution.walk" (list $root .) -}}
  {{- end -}}
{{- end -}}
{{- end -}}

{{- define "athenz-distribution.cliImage" -}}
{{- if .Values.hooks.cliImage -}}{{ .Values.hooks.cliImage }}{{- else -}}{{ include "athenz-distribution.image" (list . "ghcr.io/ctyano/athenz-cli:latest") }}{{- end -}}
{{- end -}}

{{- define "athenz-distribution.hookLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
app.kubernetes.io/component: {{ .Values.phase | quote }}
{{- end -}}

{{- define "athenz-distribution.signer" -}}
{{- $signer := .Values.zts.certSigner -}}
{{- if eq $signer "keystore" -}}selfsigned
{{- else if has $signer (list "selfsigned" "external" "crypki" "vault") -}}{{ $signer }}
{{- else -}}{{ fail "zts.certSigner must be selfsigned, external, crypki, or vault (keystore is an alias for selfsigned)" }}
{{- end -}}
{{- end -}}

{{/* Producers and consumers are separate releases. Resolve the same live Secret
     in both so upgrades keep credential data and externally supplied keys. */}}
{{- define "athenz-distribution.sharedSecretName" -}}
{{- $old := printf "showcase-%s" . -}}
{{- $new := printf "athenz-%s" . -}}
{{- $name := $new -}}
{{- with lookup "v1" "Secret" "athenz" $old -}}
  {{- $name = $old -}}
  {{- $previous := . -}}
  {{- with lookup "v1" "Secret" "athenz" $new -}}
    {{- /* Either name could already belong to an unrelated Secret, for example
           the external issuer. Only switch names if the PKI data identifies one. */ -}}
    {{- $oldMatches := include "athenz-distribution.isPkiSecret" (list $old $previous) -}}
    {{- $newMatches := include "athenz-distribution.isPkiSecret" (list $new .) -}}
    {{- if eq $oldMatches $newMatches -}}
      {{- fail (printf "ambiguous PKI Secrets athenz/%s and athenz/%s" $old $new) -}}
    {{- end -}}
    {{- if $newMatches }}{{ $name = $new }}{{ end -}}
  {{- end -}}
{{- end -}}
{{- $name -}}
{{- end -}}

{{- define "athenz-distribution.isPkiSecret" -}}
{{- $name := index . 0 -}}
{{- $secret := index . 1 -}}
{{- $data := default dict $secret.data -}}
{{- if hasSuffix "-core-pki" $name -}}
  {{- if hasKey ($secret.metadata.annotations | default dict) "showcase.athenz.io/pki-mode" -}}true{{- end -}}
{{- else if hasSuffix "-service-keys" $name -}}
  {{- if regexMatch "[.](public|private)[.]pem( |$)" (join " " (keys $data)) -}}true{{- end -}}
{{- else if hasKey $data "zms.private.pem" -}}true
{{- end -}}
{{- end -}}

{{- define "athenz-distribution.bootstrapAccount" -}}
{{- if lookup "v1" "ServiceAccount" "athenz" "showcase-pki" -}}showcase-pki
{{- else -}}athenz-bootstrap
{{- end -}}
{{- end -}}

{{/* An older signer can grant access to its client Secret before core exists. */}}
{{- define "athenz-distribution.corePkiAccount" -}}
{{- $oldAccount := lookup "v1" "ServiceAccount" "athenz" "showcase-core-pki" -}}
{{- if or $oldAccount (and (has . (list "crypki" "vault")) (lookup "rbac.authorization.k8s.io/v1" "RoleBinding" . "showcase-core-signer-client")) -}}showcase-core-pki
{{- else -}}athenz-core-pki
{{- end -}}
{{- end -}}

{{/* The PKI release also creates this account when pki.existing is true. */}}
{{- define "athenz-distribution.legacyPki" -}}
{{- $name := include "athenz-distribution.bootstrapAccount" . -}}
{{- $account := lookup "v1" "ServiceAccount" "athenz" $name -}}
{{- if $account -}}
  {{- $owner := index ($account.metadata.annotations | default dict) "meta.helm.sh/release-name" -}}
  {{- $role := printf "%s-%s" $owner (ternary "showcase-bootstrap" "bootstrap" (eq $name "showcase-pki")) -}}
  {{- if and $owner (not (hasKey ($account.metadata.annotations | default dict) "showcase.athenz.io/core-bootstrap")) (lookup "rbac.authorization.k8s.io/v1" "Role" "athenz" $role) -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{- define "athenz-distribution.coreSecrets" -}}
athenz-cacert athenz-zms-keys athenz-zms-certs athenz-zts-keys athenz-zts-certs athenz-ui-keys athenz-admin-keys
{{- end -}}
{{- define "athenz-distribution.optionalSecrets" -}}
athenz-idp-keys athenz-idp-certs athenz-zms-syncer-keys athenz-zms-syncer-certs
{{- end -}}

{{- define "athenz-distribution.crypkiTLS" -}}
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
{{- define "athenz-distribution.legacyIssuers" -}}
{{- with lookup "v1" "Secret" "athenz" (include "athenz-distribution.sharedSecretName" "pki") -}}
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
