set -eu
umask 077
work=$(mktemp -d)
cd "$work"
# Only hook-owned scratch files are written here.
cleanup_work() { rm -f "$work"/*; rmdir "$work"; }
trap cleanup_work EXIT
account=/var/run/secrets/kubernetes.io/serviceaccount
api=https://kubernetes.default.svc
kube() {
    curl -sS --max-time 30 --cacert "$account/ca.crt" -H "Authorization: Bearer $(cat "$account/token")" "$@"
}
