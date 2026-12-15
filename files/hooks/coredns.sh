config="$api/api/v1/namespaces/$COREDNS_NAMESPACE/configmaps/$COREDNS_CONFIGMAP"
deployment="$api/apis/apps/v1/namespaces/$COREDNS_NAMESPACE/deployments/$COREDNS_DEPLOYMENT"
status=$(kube -o config.json -w '%{http_code}' "$config")
case "$status" in
    404) echo "CoreDNS ConfigMap missing; skipping rewrite"; exit 0 ;;
    200) ;;
    *) echo "Reading CoreDNS ConfigMap returned HTTP $status" >&2; exit 1 ;;
esac
jq -ej '.data.Corefile | strings' config.json > original
marker='# athenz-showcase rustfs rewrite'
case "$1" in
    add)
        if grep -Fq -e "$marker" -e "$DNS_NAME" original; then exit 0; fi
        awk -v marker="$marker" '
            function escapeDots(name) { gsub(/[.]/, "[.]", name); return name }
            { print }
            !added && /^[ \t]*ready[ \t]*$/ {
                match($0, /^[ \t]*/)
                indent = substr($0, 1, RLENGTH)
                host = ENVIRON["DNS_NAME"]
                domain = ENVIRON["CLUSTER_DOMAIN"]
                ns = escapeDots(ENVIRON["COREDNS_NAMESPACE"])
                cluster = escapeDots(domain)
                print indent marker
                print indent "rewrite name regex ^[a-zA-Z0-9-]+[.]" escapeDots(host) "([.]" ns "[.]svc[.]" cluster "|[.]svc[.]" cluster "|[.]" cluster ")?[.]?$ " host ".svc." domain ". answer auto"
                added = 1
            }
            END { if (!added) { print "CoreDNS Corefile has no ready directive" > "/dev/stderr"; exit 1 } }
        ' original > updated
        ;;
    remove)
        grep -Fq "$marker" original || exit 0
        awk -v marker="$marker" 'index($0, marker) { getline; next } { print }' original > updated
        ;;
    *) exit 1 ;;
esac
jq --rawfile corefile updated '{metadata: {resourceVersion: .metadata.resourceVersion}, data: {Corefile: $corefile}}' config.json > patch.json
patch() {
    kube -f -o /dev/null -X PATCH -H 'Content-Type: application/merge-patch+json' --data-binary @patch.json "$1"
}
patch "$config"
jq -n --arg time "$(date +%s)" '{spec: {template: {metadata: {annotations: {"athenz-showcase/rewrite-updated": $time}}}}}' > patch.json
patch "$deployment"
deadline=$(( $(date +%s) + 180 ))
while [ "$(date +%s)" -lt "$deadline" ]; do
    kube -f "$deployment" > status.json
    if jq -e '(.spec.replicas // 1) as $n | (.status.observedGeneration // 0) >= .metadata.generation and (.status.updatedReplicas // 0) == $n and (.status.readyReplicas // 0) == $n' status.json >/dev/null; then exit 0; fi
    sleep 3
done
echo 'CoreDNS rollout did not complete' >&2
exit 1
