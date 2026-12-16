#!/usr/bin/env bash
# From the chart root: bash scripts/test-core-pki.sh selfsigned|crypki|vault [Helm flags]
# Requires kind, Docker, kubectl, Helm, OpenSSL and jq. Uses a dedicated cluster.
set -euo pipefail
signer=${1:?specify selfsigned, crypki or vault}
case "$signer" in selfsigned|crypki|vault) ;; *) exit 2 ;; esac
shift
test_dir=$(mktemp -d)
cluster="core-pki-${test_dir##*.}"
cluster=$(printf '%s' "$cluster" | tr '[:upper:]' '[:lower:]')
export KUBECONFIG="$test_dir/config"
cleanup() {
  kind delete cluster --name "$cluster" --kubeconfig "$KUBECONFIG"
  rm -f "$KUBECONFIG"
  rmdir "$test_dir"
}
trap cleanup EXIT
kind create cluster --name "$cluster" --kubeconfig "$KUBECONFIG" --wait 3m
[[ $(kubectl config current-context) == "kind-$cluster" ]]
kubectl -n kube-system rollout status deployment/coredns --timeout=3m

if [[ $signer != selfsigned ]]; then
  helm install "showcase-$signer" . -n default --set "phase=$signer" "$@" --wait --timeout 15m
  [[ -z $(kubectl get namespace athenz --ignore-not-found -o name) ]]
fi
core_args=(-n default --set phase=core "$@" --wait --wait-for-jobs --timeout 15m)
helm install showcase-core . "${core_args[@]}" --set "zts.certSigner=$signer"

# Exercise the same ZTS registration and certificate request as the identity provider.
helm template verify-issuer . --set phase=identityprovider "$@" --show-only templates/identityprovider-bootstrap.yaml |
  kubectl create -f -
kubectl -n athenz wait --for=condition=complete job/verify-issuer-register --timeout=10m
openssl verify \
  -CAfile <(kubectl -n athenz get secret athenz-cacert -o json | jq -jr '.data["ca.cert.pem"]|@base64d') \
  <(kubectl -n athenz get secret identityprovider-tls -o json | jq -jr '.data["tls.crt"]|@base64d')

# Resource versions alone cannot distinguish data changes from metadata updates.
pki_digest() {
  kubectl -n athenz get secrets -o json |
    jq -cS '[.items[] | [.metadata.name,.data]] | sort' | openssl dgst -sha256
}
before=$(pki_digest)
upgrade_signer=$signer
if [[ $signer == selfsigned ]]; then upgrade_signer=keystore; fi
helm upgrade showcase-core . "${core_args[@]}" --set "zts.certSigner=$upgrade_signer"
[[ $(pki_digest) == "$before" ]]
other=vault
if [[ $signer == vault ]]; then other=crypki; fi
if helm upgrade showcase-core . "${core_args[@]}" --set "zts.certSigner=$other"; then
  echo "An in-place signer change unexpectedly succeeded" >&2
  exit 1
fi
[[ $(pki_digest) == "$before" ]]
helm uninstall showcase-core -n default --wait
kubectl get namespace athenz -o name
kubectl -n athenz get secret identityprovider-tls -o name
[[ -z $(kubectl -n athenz get secret athenz-cacert --ignore-not-found -o name) ]]
