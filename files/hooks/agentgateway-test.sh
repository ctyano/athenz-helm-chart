set -euo pipefail
# Adapted from the distribution's kubernetes/agentgateway Makefile.
export CURL_CA_BUNDLE=/ca/ca.cert.pem
test -s /demo/password
zms() {
    zms-cli -z https://athenz-zms-server.athenz:4443/zms/v1 -c /ca/ca.cert.pem \
        -cert /admin/athenz_admin.cert.pem -key /admin/athenz_admin.private.pem -d mcpdemo "$@"
}
umask 077
scratch=$(mktemp -d /dev/shm/mcpdemo.XXXXXX)
trap 'rm -f "$scratch"/*; rmdir "$scratch"' EXIT

zts=https://athenz-zts-server.athenz:4443/zts/v1
keycloak=http://keycloakx-http.keycloak/realms/mcpdemo
mcp=https://agentgateway.athenz:8443/mcp
agent_cert=$scratch/agent.cert.pem
agent_key=$scratch/agent.key.pem
key_id=$(openssl rand -hex 8)
openssl genrsa -out "$agent_key" 2048
openssl pkey -in "$agent_key" -pubout -out "$scratch/agent.pub.pem"
zms add-public-key agent "$key_id" "$scratch/agent.pub.pem"
trap '
    zms delete-public-key agent "$key_id" >/dev/null 2>&1 || :
    rm -f "$scratch"/*
    rmdir "$scratch"
' EXIT

# Domain and policy updates propagate to ZTS asynchronously.
attempt=1
while ! zts-svccert -zts "$zts" -cacert /ca/ca.cert.pem -domain mcpdemo -service agent \
    -provider sys.auth.zts -instance mcpdemo.agent -dns-domain zts.athenz.cloud \
    -spiffe-svid -private-key "$agent_key" -key-version "$key_id" \
    -cert-file "$agent_cert" -signer-cert-file "$scratch/signer.pem" > "$scratch/register.log" 2>&1
do
    if [ "$attempt" -ge 20 ]; then
        echo 'ZTS did not issue the agent certificate after the ZMS updates' >&2
        exit 1
    fi
    attempt=$((attempt + 1))
    sleep 3
done

for user in reader writer; do
    echo "Requesting the Keycloak ID token for $user"
    # curl --data-urlencode reads the entire file, including any trailing newline.
    curl -fsS --max-time 15 -d grant_type=password -d client_id=mcpdemo-agent \
        -d "username=$user" --data-urlencode password@/demo/password \
        --data-urlencode 'scope=openid email' "$keycloak/protocol/openid-connect/token" \
        | jq -ej '.id_token' > "$scratch/id-token"

    echo "Requesting the ID-JAG for $user"
    curl -fsS --max-time 15 --cert "$agent_cert" --key "$agent_key" "$zts/oauth2/token" \
        -d grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
        -d requested_token_type=urn:ietf:params:oauth:token-type:id-jag \
        -d subject_token_type=urn:ietf:params:oauth:token-type:id_token \
        --data-urlencode "subject_token@$scratch/id-token" --data-urlencode "audience=$zts" \
        --data-urlencode 'scope=mcpdemo:role.mcp-read mcpdemo:role.mcp-write' \
        | jq -ej 'select(.issued_token_type == "urn:ietf:params:oauth:token-type:id-jag") | .access_token' > "$scratch/id-jag"

    echo "Redeeming the ID-JAG for $user"
    curl -fsS --max-time 15 --cert "$agent_cert" --key "$agent_key" "$zts/oauth2/token" \
        -d grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer \
        -d openid_issuer=true --data-urlencode "assertion@$scratch/id-jag" \
        | jq -ej '.access_token' > "$scratch/$user.token"

    jq -Re --arg user "$user" --arg issuer "$zts" \
        'split(".")[1] | gsub("-"; "+") | gsub("_"; "/") | @base64d | fromjson |
         .iss == $issuer and (.aud == "mcpdemo" or .aud == ["mcpdemo"]) and
         .sub == ("mcpdemo:ext." + $user + "@athenz.io") and
         (.scp | sort) == (if $user == "reader" then ["mcp-read"] else ["mcp-read", "mcp-write"] end) and
         (.cnf["x5t#S256"] | length == 43)' "$scratch/$user.token" >/dev/null
    printf 'Authorization: Bearer %s\n' "$(cat "$scratch/$user.token")" > "$scratch/$user.header"
done
echo 'PASS ZTS issued ID-JAGs and certificate-bound access tokens with the expected users and roles'

cat > "$scratch/mcp.headers" <<'HEADERS'
Content-Type: application/json
Accept: application/json, text/event-stream
MCP-Protocol-Version: 2025-06-18
HEADERS
printf 'Authorization: Bearer %s\n' "$(cat "$scratch/id-jag")" > "$scratch/id-jag.header"

initialize='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"athenz-demo","version":"1.0"}}}'
initialized='{"jsonrpc":"2.0","method":"notifications/initialized"}'
list='{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
snapshot='{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"browser_snapshot","arguments":{}}}'
click='{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"browser_click","arguments":{"target":"#approve"}}}'

status=$(curl -sS --max-time 15 --cert "$agent_cert" --key "$agent_key" \
    -H "@$scratch/mcp.headers" -d "$initialize" -o /dev/null -w '%{http_code}' "$mcp")
test "$status" = 401
echo 'PASS missing access token is rejected'

status=$(curl -sS --max-time 15 --cert "$agent_cert" --key "$agent_key" \
    -H "@$scratch/mcp.headers" -H "@$scratch/id-jag.header" -d "$initialize" \
    -o /dev/null -w '%{http_code}' "$mcp")
test "$status" = 401
echo 'PASS an ID-JAG cannot be used as an MCP access token'

status=$(curl -sS --max-time 15 --cert /admin/athenz_admin.cert.pem --key /admin/athenz_admin.private.pem \
    -H "@$scratch/mcp.headers" -H "@$scratch/reader.header" -d "$initialize" \
    -o /dev/null -w '%{http_code}' "$mcp")
test "$status" = 403
echo 'PASS the same token is rejected with a different trusted certificate'

# Each user negotiates a separate MCP session and gets a fresh browser page.
for user in writer reader; do
    echo "Initializing the Playwright MCP session for $user"
    curl -fsS --max-time 30 --cert "$agent_cert" --key "$agent_key" \
        -H "@$scratch/mcp.headers" -H "@$scratch/$user.header" -d "$initialize" \
        -D "$scratch/headers" -o /dev/null "$mcp"
    awk 'tolower($1) == "mcp-session-id:" {sub(/\r$/, ""); print}' "$scratch/headers" > "$scratch/session"
    test -s "$scratch/session"
    cat "$scratch/mcp.headers" "$scratch/$user.header" "$scratch/session" > "$scratch/request.headers"
    curl -fsS --max-time 15 --cert "$agent_cert" --key "$agent_key" \
        -H "@$scratch/request.headers" -d "$initialized" -o /dev/null "$mcp"

    for step in list before click after; do
        case "$step" in
            list) body=$list ;;
            before) body=$snapshot ;;
            click) body=$click ;;
            after) body=$(printf '%s' "$snapshot" | jq -c '.id = 5') ;;
        esac
        status=$(curl -sS --max-time 30 --cert "$agent_cert" --key "$agent_key" \
            -H "@$scratch/request.headers" -d "$body" \
            -o "$scratch/response" -w '%{http_code}' "$mcp")
        echo "$user $step returned HTTP $status"

        # Streamable HTTP returns JSON directly or in an SSE data event.
        sed -n '/^data: /s/^data: //p' "$scratch/response" > "$scratch/result"
        if [ ! -s "$scratch/result" ]; then
            cp "$scratch/response" "$scratch/result"
        fi
        if [ "$user" = reader ] && [ "$step" = click ]; then
            test "$status" = 400
            jq -e '.error != null' "$scratch/result" >/dev/null
            continue
        fi
        test "$status" = 200
        jq -e '.result != null and .result.isError != true' "$scratch/result" >/dev/null
        case "$step" in
            list)
                jq -e --arg user "$user" '[.result.tools[].name] | sort ==
                    (if $user == "reader" then ["browser_snapshot"] else ["browser_click", "browser_snapshot"] end)' \
                    "$scratch/result" >/dev/null ;;
            before|after)
                checked=false
                if [ "$user" = writer ] && [ "$step" = after ]; then
                    checked=true
                fi
                jq -e --argjson checked "$checked" 'any(.result.content[]; .type == "text" and
                    (.text | contains("checkbox \"Approve request\"")) and
                    ((.text | contains("[checked]")) == $checked))' "$scratch/result" >/dev/null ;;
        esac
    done
    curl -fsS --max-time 15 --cert "$agent_cert" --key "$agent_key" \
        -X DELETE -H "@$scratch/request.headers" -o /dev/null "$mcp"
    echo "PASS $user tool discovery, click authorization and checkbox state"
done
