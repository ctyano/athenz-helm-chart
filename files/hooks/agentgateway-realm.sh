# Share Keycloak with oauth2 without restarting the Pod or replacing its realm.
server=http://keycloakx-http.keycloak
realm=$server/realms/mcpdemo
kube -f "$api/api/v1/namespaces/athenz/secrets/agentgateway-mcp-user" > user.json
jq -ej '.data.password | @base64d | select(length > 0)' user.json > password
code=$(curl -sS --max-time 15 --retry 10 --retry-all-errors --retry-delay 3 \
    -o /dev/null -w '%{http_code}' "$realm/.well-known/openid-configuration")
case "$code" in
    200) ;;
    404)
        curl -fsS --max-time 15 "$server/realms/master/protocol/openid-connect/token" \
            -d grant_type=password -d client_id=admin-cli --data-urlencode "username=$ADMIN_USER" \
            --data-urlencode password@/admin/password -o admin.json
        jq -er '.access_token | select(length > 0) | "Authorization: Bearer \(.)"' admin.json > headers
        jq --rawfile password password '.users[].credentials = [{type:"password", value:$password}]' \
            /realm/mcpdemo-realm.json > realm.json
        curl -fsS --max-time 30 "$server/admin/realms" -H @headers -H 'Content-Type: application/json' \
            --data-binary @realm.json -o /dev/null
        ;;
    *) echo "Keycloak realm lookup failed with HTTP $code" >&2; exit 1 ;;
esac
# A pre-existing realm may belong to another installation. Never reset its users.
for user in reader writer; do
    curl -fsS --max-time 15 "$realm/protocol/openid-connect/token" \
        -d grant_type=password -d client_id=mcpdemo-agent -d "username=$user" \
        --data-urlencode password@password -o /dev/null
done
