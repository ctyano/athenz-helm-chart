# Arguments following the type are jq --rawfile bindings for stringData.
write_secret() {
    local mode=$1 namespace=$2 name=$3 kind=$4
    shift 4
    local collection="$api/api/v1/namespaces/$namespace/secrets"
    jq -n "$@" '{stringData: $ARGS.named}' > patch.json
    local status
    status=$(kube -o /dev/null -w '%{http_code}' -X PATCH -H 'Content-Type: application/merge-patch+json' \
        --data-binary @patch.json "$collection/$name")
    case "$status" in
        200) return ;;
        404) [ "$mode" = upsert ] || { echo "Missing Secret $namespace/$name" >&2; return 1; } ;;
        *) echo "Patching Secret $namespace/$name returned HTTP $status" >&2; return 1 ;;
    esac
    jq --arg name "$name" --arg kind "$kind" '. + {metadata: {name: $name}, type: $kind}' patch.json > create.json
    kube -f -o /dev/null -H 'Content-Type: application/json' --data-binary @create.json "$collection"
}
