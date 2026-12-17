{{- define "athenz-distribution.agentgateway" -}}
{{- $root := index . 0 -}}
{{- $resource := index . 1 -}}
{{- if and (eq $resource.metadata.name "agentgateway-showcase") (has $resource.kind (list "Service" "Deployment")) -}}
  {{- $_ := set $resource.metadata "name" "agentgateway" -}}
{{- end -}}
{{- if and (eq $resource.kind "Deployment") (eq $resource.metadata.name "agentgateway") -}}
  {{- $pod := $resource.spec.template.spec -}}
  {{- $_ := set $resource.spec.template.metadata "annotations" (mergeOverwrite
      ($resource.spec.template.metadata.annotations | default dict)
      (dict "athenz.io/config-revision" (toString $root.Release.Revision))) -}}
  {{- range $pod.volumes -}}
    {{- if eq .name "tls" -}}
      {{- $_ := set .secret "secretName" "agentgateway-tls" -}}
    {{- else if eq .name "jwks" -}}
      {{- $_ := unset . "configMap" -}}
      {{- $_ := set . "emptyDir" dict -}}
    {{- end -}}
  {{- end -}}
  {{- /* Fetch the public signing keys on each rollout. ZTS key IDs include its Pod name. */ -}}
  {{- $fetch := dict
    "name" "zts-jwks"
    "image" (include "athenz-distribution.image" (list $root $root.Values.hooks.apiImage))
    "imagePullPolicy" $root.Values.imagePullPolicy
    "command" (list "/bin/sh" "-ec")
    "args" (list "curl -fsS --max-time 15 --cacert /ca/ca.cert.pem 'https://athenz-zts-server.athenz:4443/zts/v1/oauth2/keys?rfc=true' -o /jwks/keys.json\njq -e '.keys | length > 0' /jwks/keys.json >/dev/null")
    "volumeMounts" (list
      (dict "name" "ca" "mountPath" "/ca" "readOnly" true)
      (dict "name" "jwks" "mountPath" "/jwks"))
  -}}
  {{- $_ := set $pod "initContainers" (append ($pod.initContainers | default list) $fetch) -}}
{{- end -}}
{{- end -}}
