for name in identityprovider-jwt identityprovider-tls; do
    status=$(kube -X DELETE -o /dev/null -w '%{http_code}' "$api/api/v1/namespaces/athenz/secrets/$name")
    case "$status" in
        200|202|404) ;;
        *) echo "Deleting Secret $name returned HTTP $status" >&2; exit 1 ;;
    esac
done
