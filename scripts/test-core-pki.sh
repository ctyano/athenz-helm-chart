#!/usr/bin/env bash
# From the chart root: bash scripts/test-core-pki.sh selfsigned|external|crypki|vault [Helm flags]
# Requires kind, Docker, kubectl, Helm, OpenSSL and jq. Uses a dedicated cluster.
# Set INITIAL_CHART to an older core-bootstrap chart to exercise an upgrade.
set -euo pipefail
signer=${1:?specify selfsigned, external, crypki or vault}
case "$signer" in selfsigned|external|crypki|vault) ;; *) exit 2 ;; esac
shift
initial_chart=${INITIAL_CHART:-.}
test_dir=$(mktemp -d)
cluster="core-pki-${test_dir##*.}"
cluster=$(printf '%s' "$cluster" | tr '[:upper:]' '[:lower:]')
export KUBECONFIG="$test_dir/config"
cleanup() {
  kind delete cluster --name "$cluster" --kubeconfig "$KUBECONFIG"
  rm -f "$KUBECONFIG" "$test_dir"/{root.key,root.crt,issuer.key,issuer.crt,issuer.csr,issued.crt}
  rmdir "$test_dir"
}
trap cleanup EXIT
kind create cluster --name "$cluster" --kubeconfig "$KUBECONFIG" --wait 3m
[[ $(kubectl config current-context) == "kind-$cluster" ]]
kubectl -n kube-system rollout status deployment/coredns --timeout=3m

if [[ $signer == external ]]; then
  bash scripts/create-test-intermediate.sh "$test_dir"
  kubectl create namespace athenz
  kubectl -n athenz create secret generic test-issuer --from-file=tls.key="$test_dir/issuer.key" \
    --from-file=tls.crt="$test_dir/issuer.crt" --from-file=ca.crt="$test_dir/root.crt"
elif [[ $signer != selfsigned ]]; then
  helm install "athenz-$signer" "$initial_chart" -n default --set "phase=$signer" "$@" --wait --timeout 15m
  [[ -z $(kubectl get namespace athenz --ignore-not-found -o name) ]]
fi
core_args=(-n default --set phase=core "$@" --wait --wait-for-jobs --timeout 15m)
if [[ $signer == external ]]; then core_args+=(--set zts.externalSignerSecret=test-issuer); fi
helm install athenz-core "$initial_chart" "${core_args[@]}" --set "zts.certSigner=$signer"

# Compare UIDs as well as data so replacing a credential Secret also fails.
pki_digest() {
  kubectl -n athenz get secrets -o json |
    jq -cS '[.items[] | [.metadata.name,.metadata.uid,.data]] | sort' | openssl dgst -sha256
}
before=$(pki_digest)
upgrade_signer=$signer
if [[ $signer == selfsigned ]]; then upgrade_signer=keystore; fi
helm upgrade athenz-core . "${core_args[@]}" --set "zts.certSigner=$upgrade_signer"
[[ $(pki_digest) == "$before" ]]

# Exercise the same ZTS registration and certificate request as the identity provider.
helm template verify-issuer . --dry-run=server --set phase=identityprovider "$@" --show-only templates/identityprovider-bootstrap.yaml |
  kubectl create -f -
kubectl -n athenz wait --for=condition=complete job/verify-issuer-register --timeout=10m
openssl verify \
  -CAfile <(kubectl -n athenz get secret athenz-cacert -o json | jq -jr '.data["ca.cert.pem"]|@base64d') \
  <(kubectl -n athenz get secret identityprovider-tls -o json | jq -jr '.data["tls.crt"]|@base64d')

if [[ $signer == external ]]; then
  kubectl -n athenz get secret identityprovider-tls -o json | jq -jr '.data["tls.crt"]|@base64d' |
    openssl x509 -out "$test_dir/issued.crt"
  openssl verify -CAfile "$test_dir/root.crt" -untrusted "$test_dir/issuer.crt" "$test_dir/issued.crt"
  expected=$(openssl x509 -in "$test_dir/issuer.crt" -noout -subject -nameopt RFC2253)
  actual=$(openssl x509 -in "$test_dir/issued.crt" -noout -issuer -nameopt RFC2253)
  [[ ${expected#*=} == "${actual#*=}" ]]
  kubectl -n athenz get secret athenz-zts-keys -o json | jq -e '.data | has("ca.private.pem") | not'
fi

before=$(pki_digest)
other=vault
if [[ $signer == vault ]]; then other=crypki; fi
if helm upgrade athenz-core . "${core_args[@]}" --set "zts.certSigner=$other"; then
  echo "An in-place signer change unexpectedly succeeded" >&2
  exit 1
fi
[[ $(pki_digest) == "$before" ]]
helm uninstall athenz-core -n default --wait
kubectl get namespace athenz -o name
kubectl -n athenz get secret identityprovider-tls -o name
[[ -z $(kubectl -n athenz get secret athenz-cacert --ignore-not-found -o name) ]]
if [[ $signer == external ]]; then kubectl -n athenz get secret test-issuer -o name; fi
