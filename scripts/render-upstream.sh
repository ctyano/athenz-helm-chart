#!/bin/sh
set -eu

if [ "$#" -ne 2 ] || [ -e "$2" ] || [ -L "$2" ]; then
  echo "Usage: sh scripts/render-upstream.sh UPSTREAM_CHECKOUT NEW_OUTPUT_DIRECTORY" >&2
  exit 1
fi

upstream=$1
output=$2
policy_module=kubernetes/athenz-identityprovider/kustomize/athenz-identityprovider-policy
if [ ! -e "$upstream/$policy_module/.git" ]; then
  echo "Initialize the upstream submodule at $policy_module before rendering." >&2
  exit 1
fi

staging=$(mktemp -d)
trap 'find "$staging" -depth -delete' EXIT

# Use only files from the selected commit and its pinned policy submodule.
upstream_commit=$(git -C "$upstream" rev-parse HEAD)
git -C "$upstream" archive --output="$staging/upstream.tar" "$upstream_commit" kubernetes
tar -xf "$staging/upstream.tar" -C "$staging"
policy_commit=$(git -C "$upstream" rev-parse "$upstream_commit:$policy_module")
git -C "$upstream/$policy_module" archive --output="$staging/policy.tar" "$policy_commit"
tar -xf "$staging/policy.tar" -C "$staging/$policy_module"

source=$staging/kubernetes
files=$staging/files
for component in \
  crypki:crypki-softhsm vault:vault \
  core:athenz-db core:athenz-cli core:athenz-zms-server core:athenz-zts-server core:athenz-ui \
  identityprovider:athenz-identityprovider \
  workloads:athenz-authorizer workloads:athenz-authzenvoy workloads:athenz-authzwebhook \
  workloads:athenz-authzproxy workloads:athenz-client \
  oauth2:athenz-oauth2 rustfs:rustfs syncer:athenz-zms-syncer
do
  phase=${component%%:*}
  name=${component#*:}
  kustomization=$source/$name/kustomize
  destination=$files/manifests/$phase/$name
  mkdir -p "$destination"

  # Helm supplies the Secrets. Removing the generators avoids loading local keys and certificates.
  yq -i 'del(.secretGenerator)' "$kustomization/kustomization.yaml"
  if [ "$name" = athenz-identityprovider ]; then
    # The upstream Make recipe writes this attestation Secret at deployment time.
    yq -i 'del(.resources[] | select(. == "secret.yaml"))' "$kustomization/kustomization.yaml"
  fi
  kubectl kustomize "$kustomization" > "$staging/resources.yaml"
  awk -v outdir="$destination" -v component="$name" '
    function emit(    path) {
      if (document == "") return
      if (kind == "Secret" || kind == "Namespace") return
      # Vault configuration comes from the chart templates and their value overrides.
      if (component == "vault" && kind == "ConfigMap" &&
          (name == "vault-bootstrap" || name == "envoy-config")) return
      if (kind !~ /^[A-Za-z]+$/ || name !~ /^[A-Za-z0-9.-]+$/) {
        print "Invalid Kustomize resource metadata in " component > "/dev/stderr"
        failed = 1
        return
      }
      path = outdir "/" tolower(kind) "-" name ".yaml"
      if (path in written) {
        print "Duplicate Kustomize resource in " component ": " kind "/" name > "/dev/stderr"
        failed = 1
        return
      }
      written[path] = 1
      count++
      printf "%s", "---\n" document > path
      close(path)
    }
    /^---[[:space:]]*$/ {
      emit()
      document = kind = name = ""
      in_metadata = 0
      next
    }
    {
      document = document $0 "\n"
      if ($0 ~ /^kind: /) kind = $2
      if ($0 ~ /^metadata:[[:space:]]*$/) in_metadata = 1
      else if ($0 ~ /^[^[:space:]]/) in_metadata = 0
      if (in_metadata && $0 ~ /^  name: /) name = $2
    }
    END {
      emit()
      if (!count && !failed) print "No resources rendered for " component > "/dev/stderr"
      if (failed || !count) exit 1
    }
  ' "$staging/resources.yaml"
done

# The Kubernetes authorizer mounts these ConfigMaps from the gRPC example.
policy=$source/athenz-grpc-authorizer/policy
authorizer=$files/manifests/workloads/athenz-authorizer
if [ ! -f "$authorizer/configmap-authorizer-config.yaml" ]; then
  kubectl --namespace athenz create configmap authorizer-config \
    --from-file=config.yaml="$policy/envoy/config.yaml" \
    --dry-run=client -o yaml > "$authorizer/configmap-authorizer-config.yaml"
fi
if [ ! -f "$authorizer/configmap-authorizer-policy.yaml" ]; then
  kubectl --namespace athenz create configmap authorizer-policy \
    --from-file=envoy.authz.rego="$policy/envoy/envoy.authz.rego" \
    --from-file=functions.rego="$policy/envoy/functions.rego" \
    --from-file=system_log.rego="$policy/system.log.rego" \
    --from-file=data.yaml="$policy/envoy/data.yaml" \
    --dry-run=client -o yaml > "$authorizer/configmap-authorizer-policy.yaml"
fi

mkdir -p "$files/keycloak" "$files/vault"
cp "$source/keycloak/kustomize/realm.json" "$files/keycloak/realm.json"
cp "$source/vault/kustomize/envoy/config.yaml" "$files/vault/envoy.yaml"

mv "$files" "$output"
