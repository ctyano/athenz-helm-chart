set -eu
zms_url=https://athenz-zms-server.athenz:4443/zms/v1
zms() {
    zms-cli -z "$zms_url" -cert /admin/athenz_admin.cert.pem -key /admin/athenz_admin.private.pem \
        -c /ca/ca.cert.pem -d mcpdemo "$@"
}
request() {
    curl -sS --max-time 15 --cert /admin/athenz_admin.cert.pem --key /admin/athenz_admin.private.pem \
        --cacert /ca/ca.cert.pem -o /dev/null "$@"
}
status=$(request -w '%{http_code}' "$zms_url/domain/mcpdemo")
case "$status" in
    200) ;;
    404) request -f "$zms_url/domain" -H 'Content-Type: application/json' \
             -d '{"name":"mcpdemo","adminUsers":["user.athenz_admin"]}' ;;
    *) echo "ZMS lookup failed with HTTP $status" >&2; exit 1 ;;
esac
zms set-external-member-validator com.yahoo.athenz.auth.impl.EmailClaimExternalMemberValidator
zms set-domain-template identity_provisioning instanceprovider=sys.auth.zts service=agent
zms set-service-client-id agent mcpdemo-agent
# Creation commands reject duplicates. Leave previously registered resources intact.
ensure() {
    kind=$1
    shift
    status=$(request -w '%{http_code}' "$zms_url/domain/mcpdemo/$kind/$2")
    case "$status" in
        200) return 0 ;;
        404) ;;
        *) echo "ZMS $kind lookup failed with HTTP $status" >&2; exit 1 ;;
    esac
    # ZMS refreshes external member validators once a minute.
    attempt=1
    until result=$(zms "$@" 2>&1); do
        case "$result" in
            *"External member validator for domain mcpdemo is not available"*)
                if [ "$attempt" -lt 25 ]; then
                    attempt=$((attempt + 1))
                    sleep 3
                    continue
                fi ;;
        esac
        printf '%s\n' "$result" >&2
        exit 1
    done
}
ensure role add-regular-role mcp-read mcpdemo:ext.reader@athenz.io mcpdemo:ext.writer@athenz.io
ensure role add-regular-role mcp-write mcpdemo:ext.writer@athenz.io
ensure role add-regular-role jag-exchangers mcpdemo.agent
ensure policy add-policy issue-read-jag grant zts.jag_exchange to jag-exchangers on role.mcp-read
ensure policy add-policy issue-write-jag grant zts.jag_exchange to jag-exchangers on role.mcp-write
