# Athenz Distribution Helm chart

This chart installs the Kubernetes setups described in [`SHOWCASES_KUBERNETES.md`](https://github.com/athenz-community/athenz-distribution/blob/main/docs/SHOWCASES_KUBERNETES.md) and [`SHOWCASES_USERAUTH_KUBERNETES.md`](https://github.com/athenz-community/athenz-distribution/blob/main/docs/SHOWCASES_USERAUTH_KUBERNETES.md) with Helm. It bundles the Kustomize resources and configuration in the chart, and uses Helm hook Jobs to create certificates, register Athenz resources, and create the RustFS bucket. No long-running operator is required.

## Installation

With Helm configured for a running Kubernetes cluster, run the commands for your setup from any directory. Helm downloads the chart directly from the GitHub archive. No Git checkout, Helm repository setup, or OCI registry is required. Creating a KinD cluster and loading local images are outside the scope of this chart.

Install each phase as a separate Helm release in `athenz`. Wait for each command to succeed before starting the next phase. For a new namespace, the first command uses `--create-namespace`. If that command installs `core`, `--set namespaces.create=false` prevents the chart from creating `athenz` a second time.

The examples use release names such as `athenz-core`. Check them with `helm list -n athenz`. For existing installations, run `helm list -A` and keep each release's original name and namespace for upgrades, tests, and uninstallation. Changing `-n` does not move a release.

- To pin all phases to one revision, replace `refs/heads/main` in each URL with the same [full commit SHA](https://github.com/ctyano/athenz-helm-chart/commits/main/).
- To use a local checkout, run the commands from the chart root and replace each chart URL with `.`.
- To share registry and storage settings across phases, add the same `-f my-values.yaml` to each install and upgrade command.

By default, the `core` bootstrap Job generates Athenz private keys inside the cluster. Helm release history can contain values and Secrets rendered by Helm, including generated Crypki transport credentials and legacy PKI material.

### Basic setup

The default `selfsigned` setup starts with `core`. Its bootstrap Job generates a self-signed CA, signs the initial certificates, and prepares public keys for the optional phases. ZMS, ZTS, and the UI wait for the Job to validate the certificates. Keep `--wait-for-jobs` on upgrades so Helm also reports validation failures when the services are already running.

```sh
helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --create-namespace --set phase=core --set namespaces.create=false \
  --wait --wait-for-jobs --timeout 15m

helm upgrade --install athenz-identityprovider \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=identityprovider --wait --timeout 15m

helm upgrade --install athenz-workloads \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=workloads --wait --timeout 15m
```

For the ZTS policy bundle showcase, add `--set athenzImageTag=v1.12.52` to
the Helm commands for `athenz-core`, `athenz-identityprovider`, and
`athenz-workloads`. You can also use a newer Athenz image tag. Once the
core and client workload are ready, deploy and test the gRPC authorizer
from the root of an `athenz-distribution` checkout.
[ZTS policy bundle showcase](https://github.com/athenz-community/athenz-distribution/blob/main/kubernetes/athenz-grpc-authorizer/README.md)

### Start with core using existing certificates

You can install `core` as the first Helm release when the `athenz` namespace and the following Kubernetes Secrets already exist. This example uses the default ZTS keystore signer and ZMS change log store. Provision the Secrets with your existing certificate and Secret management tools, or create them from PEM files as shown below.

| Secret in `athenz` | Required data keys | Purpose |
| --- | --- | --- |
| `athenz-cacert` | `ca.cert.pem` | Clients and servers use this CA bundle to verify peer certificates. The ZTS keystore signer also takes its issuer certificate from this bundle. |
| `athenz-zms-keys` | `zms.private.pem` | ZMS uses this private key to serve HTTPS and sign the domain data it sends to ZTS. |
| `athenz-zms-certs` | `zms.cert.pem` | ZMS presents this server certificate to HTTPS clients as `sys.auth.zms`. |
| `athenz-zts-keys` | `zts.private.pem`, `zts.public.pem`, plus `ca.private.pem` for a keystore signer without a separate issuer Secret | ZTS uses its service private key for TLS and to sign role tokens. At startup it registers the matching public key in ZMS. The keystore signer uses the CA private key to issue service and role certificates. |
| `athenz-zts-certs` | `zts.cert.pem` | ZTS presents this certificate as `sys.auth.zts` both when serving HTTPS and when authenticating to ZMS as a client. |
| `athenz-ui-keys` | `ui.private.pem`, `ui.public.pem`, `ui.cert.pem` | The UI uses its private key and certificate to serve HTTPS and authenticate to ZMS as `sys.auth.webui`. The UI Deployment also mounts the matching public key. |
| `athenz-admin-keys` | `athenz_admin.private.pem`, `athenz_admin.cert.pem` | ZTS init containers use this key and client certificate to authenticate to ZMS as `user.athenz_admin`, register the ZTS public key, and generate `athenz.conf`. |

Use matching PEM key pairs for each identity. You can derive the public keys with OpenSSL, for example by running `openssl pkey -in zts.private.pem -pubout -out zts.public.pem` in the prepared ZTS key directory. With the default configuration, the certificate common names are `sys.auth.zms`, `sys.auth.zts`, `sys.auth.webui` and `user.athenz_admin`. Include the service names used by clients and probes in the server certificates’ DNS SANs (for example, `athenz-zms-server.athenz`, `athenz-zts-server.athenz` and `athenz-ui.athenz`). Include the trusted issuers for the initial service certificates and ZTS-issued certificates in `athenz-cacert/ca.cert.pem`. The ZTS truststore imports every certificate in this PEM file. If one CA issues both, a single certificate suffices. The keystore signer selects the certificate in this same bundle that matches `ca.private.pem`. If multiple certificates share the signing key, place the intended ZTS issuer last among the matches.

When upgrading an existing keystore installation, verify that the bundle includes the current ZTS issuer before upgrading `core`. Upgrade `core` before removing legacy CA entries from externally managed Secrets so that replacement Pods use the new projection.

For file-based provisioning, prepare a private directory outside version control with one subdirectory per Secret. Put only the files listed for that Secret in its subdirectory, using the exact data key as the filename. With `kubectl` configured for the target cluster, run the following for a new namespace and Secrets. Skip this step for resources already provisioned.

```sh
set -e
kubectl config current-context
kubectl create namespace athenz
CERT_DIR=/path/to/prepared-secrets
for secret in athenz-cacert athenz-zms-keys athenz-zms-certs athenz-zts-keys \
              athenz-zts-certs athenz-ui-keys athenz-admin-keys; do
  kubectl -n athenz create secret generic "$secret" --from-file="$CERT_DIR/$secret/"
done
```

Install the release and check its workloads in `athenz`.

```sh
helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=core --set pki.existing=true --set namespaces.create=false \
  --wait --wait-for-jobs --timeout 15m

kubectl -n athenz get deployments,statefulsets
```

Core validates supplied Secrets and preserves their ownership. When adding an optional phase, also supply the keys that it consumes. For example, the identity provider and workloads use `athenz-service-keys`, OAuth2 uses the `athenz-idp-*` Secrets, and the syncer uses the `athenz-zms-syncer-*` Secrets. Core provides the ServiceAccount and RBAC for the registration Jobs.

### Choose the certificate issuer

Choose the signer before installing core. When core generates the initial certificates, it uses the same issuer that ZTS uses at runtime.

| `zts.certSigner` | Install order | Signing key and client credentials |
| --- | --- | --- |
| `selfsigned` (default) | core | Core generates the CA and projects its signing key into the ZTS keystore signer. `keystore` remains an alias. |
| `external` | core | ZTS uses the keystore signer with a supplied intermediate CA certificate and its matching private key. The root private key stays outside the cluster. |
| `crypki` | crypki, then core | Crypki runs the signing CA in SoftHSM. Its separate transport CA issues server and client mTLS credentials. Core reads only the client Secret in `crypki`. |
| `vault` | vault, then core | Vault PKI holds the signing key. The Vault release publishes an AppRole in `vault`. Core uses it to sign CSRs and supplies it to ZTS. |

On a new managed installation, core stages the generated keys and signed certificates in `athenz-core-pki` so that a failed Job can resume. Once the validated Secrets are in place, it replaces the staging data with a readiness flag. Upgrading core validates and reuses those credentials. A different signer or issuing CA requires an explicit trust migration. Plan renewal before expiry. The bundled Crypki and Vault integrations request 30-day leaf certificates. The bundled Vault runs in development mode and can lose its CA when restarted.

For a managed Crypki installation, set `crypki.tls.existing=true` in both releases to supply the transport credentials. Provide `ca.crt`, `server.crt`, `server.key`, `client.crt` and `client.key` in `crypki.tls.serverSecret` in namespace `crypki`, and the three client entries (`ca.crt`, `client.crt`, `client.key`) in `crypki.tls.clientSecret` in namespace `athenz`. The Crypki readiness probe uses the client pair. With `pki.existing=true` and Crypki or Vault, supply the leaf certificates and CA bundle, omit `ca.private.pem`, and provide the Crypki client Secret or `vault.appRoleSecret` (`role_id`, `secret_id`) in `athenz`.

**Upgrading existing releases.** Helm looks up the shared Secrets in `athenz` and preserves existing names, including `showcase-core-pki`, `showcase-service-keys`, and the legacy `showcase-pki`. Registration Jobs and signer releases also resolve the existing ServiceAccounts so phases can be upgraded separately. For a dry run against existing resources, use `--dry-run=server`.

Keep the old PKI release installed with its current signer. The chart retains `phase=pki` for upgrades of that release. Core recognizes the existing bootstrap ServiceAccount and reuses the PKI release's Secrets and RBAC. Existing core-only installs with a supplied `athenz-cacert` also keep their original ownership. Removing an old PKI release can delete its namespaces and all their contents. To retire it, migrate its resources and namespace ownership separately.

### Use an externally issued intermediate CA

If you already have the seven core Secrets listed above, set `zts.certSigner=external`. Core reads the intermediate's private key from `athenz-zts-keys/ca.private.pem` and selects the matching CA certificate from `athenz-cacert/ca.cert.pem`. Include the intermediate, any parent intermediates, and the public root certificate in that bundle. For a new release, run the following command.

```sh
helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=core --set zts.certSigner=external \
  --wait --wait-for-jobs --timeout 15m
```

For an existing core-only `selfsigned` release that already uses these supplied Secrets, preserve its values with `--reuse-values`. The bootstrap Job verifies the same intermediate and retains the original Secret ownership.

```sh
helm upgrade athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --reuse-values --set zts.certSigner=external \
  --wait --wait-for-jobs --timeout 15m
```

If you have only the CA credentials, create an issuer Secret in the existing `athenz` namespace and set `zts.externalSignerSecret` to its name. Core then generates the service keys and initial certificates. Use an unencrypted intermediate private key, its PEM certificate, and a PEM file containing the public parent chain through the root. Run the following commands with Helm and `kubectl` targeting the showcase cluster and the CA files in a private directory.

```sh
CA_DIR=/path/to/issuer
kubectl -n athenz create secret generic zts-issuer \
  --from-file=tls.key="$CA_DIR/intermediate.key" \
  --from-file=tls.crt="$CA_DIR/intermediate.crt" \
  --from-file=ca.crt="$CA_DIR/parent-chain.pem"

helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=core \
  --set zts.certSigner=external --set zts.externalSignerSecret=zts-issuer \
  --wait --wait-for-jobs --timeout 15m
```

The bootstrap Job checks that the intermediate is authorized to sign certificates, matches the key, and chains to a supplied root. It records the intermediate certificate's SHA-256 fingerprint. Renewing or replacing that certificate requires an explicit trust migration, even when reusing the key. Core mounts the issuer Secret read-only and leaves it in place on uninstall. When supplying both a dedicated issuer Secret and pre-issued service certificates, include the issuer and its parent chain in `athenz-cacert`. In this layout `athenz-zts-keys` needs only the ZTS service key pair.

Athenz v1.12.52 derives the authority key identifier (AKI) in issued certificates from the signer’s private key. With an ECDSA issuer or a nonstandard subject key identifier, the chart sets `athenz.crypto.authority_key_identifier=false` for ZTS so it can issue certificates that chain to that intermediate. Standard RSA issuers retain the default AKI. An explicit setting in `zts.properties` takes precedence.

### Crypki and user authentication

For a new installation, install Crypki before Athenz. Once the Crypki release is ready, the core bootstrap Job sends it the Athenz CSRs.

On shared clusters, replace the default passwords in `keycloak.adminPassword` and `keycloak.dbPassword` before installing `oauth2`.

```sh
helm upgrade --install athenz-crypki \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --create-namespace --set phase=crypki --wait --timeout 15m

helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=core --set zts.certSigner=crypki \
  --wait --wait-for-jobs --timeout 15m

helm upgrade --install athenz-oauth2 \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=oauth2 --wait --timeout 15m
```

For the full setup, also install `athenz-identityprovider` and `athenz-workloads` from the basic setup after `athenz-core`. The `oauth2` phase installs Dex, Envoy, Keycloak, and a Postgres sidecar, then registers Keycloak's external users in Athenz. The original showcase realm is bundled with Keycloak.

### Athenz ID-JAG and agentgateway

Use Helm with a disposable cluster and Athenz **1.12.53 or newer** for the servers and CLI. These commands use the default self-signed CA and install a dedicated Keycloak instance. Use a private test cluster and override the Keycloak passwords on shared networks. The demo uses HTTP inside the cluster for Keycloak.

```sh
helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --create-namespace --set phase=core --set namespaces.create=false \
  --set agentgateway.enabled=true --set athenzImageTag=v1.12.54 \
  --wait --wait-for-jobs --timeout 15m

helm upgrade --install athenz-agentgateway \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=agentgateway --set athenzImageTag=v1.12.54 --wait --timeout 15m

helm test athenz-agentgateway -n athenz --timeout 10m
```

Keep `agentgateway.enabled=true` on subsequent core upgrades. Core configures ZTS to trust the `mcpdemo` issuer and provisions the gateway credentials. If you supply your own PKI, also provide these Secrets in `athenz`.

| Secret | Required entries |
| --- | --- |
| `agentgateway-tls` | `tls.crt` and `tls.key` for `agentgateway.athenz`, trusted by `athenz-cacert` |
| `agentgateway-session` | `key` containing 32 random bytes encoded as 64 hex characters |
| `agentgateway-mcp-user` | `password` for the two demo users, without a trailing newline |

To share Keycloak, install `oauth2` first and add `--set agentgateway.installKeycloak=false` to the gateway command. Use the same `keycloak.adminUser` in both releases. Keep the same Keycloak owner on upgrades. Reserve the `mcpdemo` domain and realm for the showcase. The gateway adds the `mcpdemo` realm alongside the `athenz` realm and registers the agent, roles and ID-JAG policies in ZMS. It leaves existing demo users, roles and policies intact.

The test obtains certificate-bound access tokens for the reader and writer and calls Playwright MCP through `https://agentgateway.athenz:8443/mcp`. Both users can inspect the local page. Only the writer can click the checkbox. The test also checks rejection of missing tokens, ID-JAGs presented as access tokens and mismatched client certificates.

Rerun the gateway upgrade and test after ZTS changes its signing key ID or an ephemeral Keycloak Pod is replaced. Each gateway rollout fetches the public JWKS from ZTS and the install and upgrade hook restores a missing demo realm. The [upstream showcase](https://github.com/athenz-community/athenz-distribution/tree/main/kubernetes/agentgateway) describes the token exchange.

### ZMS Domain Syncer

- On shared clusters, override `rustfs.accessKey` and `rustfs.secretKey` or set `rustfs.createCredentialsSecret=false` to use an existing `rustfs-credentials` Secret.
- With `rustfs.patchCoreDNS=true` (the default), the RustFS hook needs permission to read and patch the CoreDNS ConfigMap and Deployment in `kube-system`.
- For the `syncer` PVC, use a default StorageClass that supports dynamic provisioning or select one with `syncer.storageClassName`.

```sh
helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --create-namespace --set phase=core --set namespaces.create=false \
  --wait --wait-for-jobs --timeout 15m

helm upgrade --install athenz-rustfs \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=rustfs --wait --timeout 15m

helm upgrade --install athenz-syncer \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=syncer --wait --timeout 15m

helm upgrade athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --reuse-values --set zts.changeLogStore=s3 \
  --wait --wait-for-jobs --timeout 15m
```

The `rustfs` phase adds a virtual hosted-style S3 rewrite rule to CoreDNS and creates a bucket in RustFS. The `syncer` phase creates a PVC and CronJob, then runs an initial sync Job using the same Pod definition. After the initial sync succeeds, the final `helm upgrade` switches ZTS to the S3 change log store. Without `syncer`, ZTS continues to fetch data directly from ZMS.

### Vault certificate signing

```sh
helm upgrade --install athenz-vault \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --create-namespace --set phase=vault --wait --timeout 15m

helm upgrade --install athenz-core \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=core --set zts.certSigner=vault \
  --wait --wait-for-jobs --timeout 15m

helm upgrade --install athenz-identityprovider \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=identityprovider --wait --timeout 15m

helm upgrade --install athenz-workloads \
  https://github.com/ctyano/athenz-helm-chart/archive/refs/heads/main.tar.gz \
  -n athenz --set phase=workloads --wait --timeout 15m
```

After Vault configures its PKI and AppRole, the core bootstrap Job requests the Athenz certificates. You can also install the `oauth2` phase after `core` if needed. This setup uses the same development Vault as the existing Vault showcase.

## Phases and execution order

| `phase` | Corresponding Make target | Work completed by the phase |
| --- | --- | --- |
| `crypki` | `deploy-kubernetes-crypki-softhsm` / `use-kubernetes-crypki-softhsm` | Prepare the Crypki transport credentials and start SoftHSM and Crypki |
| `vault` | `deploy-kubernetes-vault` / `use-kubernetes-vault` | Start Vault and publish the AppRole for core |
| `core` | `generate-certificates` / `deploy-kubernetes-athenz` | Generate or validate the PKI, then start ZMS, ZTS and UI alongside DB and CLI |
| `identityprovider` | `deploy-kubernetes-athenz-identityprovider` | Register Athenz resources and create the attestation Secret before installation |
| `workloads` | `deploy-kubernetes-athenz-workloads` | Register Athenz services, roles, and policies before installation |
| `oauth2` | `deploy-kubernetes-athenz-oauth2` | Register external Keycloak users before installation |
| `agentgateway` | `deploy-kubernetes-athenz-agentgateway` | Register the demo in ZMS, start the gateway with OPA and Playwright MCP, and configure Keycloak |
| `rustfs` | `deploy-kubernetes-rustfs` | Update CoreDNS and create a bucket |
| `syncer` | `deploy-kubernetes-athenz-zms-syncer` | Complete the initial sync Job |

`use-kubernetes-athenz-zms-syncer` corresponds to upgrading the `core` release with `zts.changeLogStore=s3`. The ZTS configuration in `use-kubernetes-crypki-softhsm` corresponds to `zts.certSigner=crypki`.

## Main values

```yaml
registries:
  internal: registry.example/athenz/
  external: registry.example/showcase/
  dockerio: mirror.example/dockerhub
  quayio: mirror.example/quay
athenzImageTag: v1.2.3
zms:
  properties:
    athenz.zms.solution_templates_reload_frequency_seconds: 30
    athenz.graceful_shutdown_timeout: 45000
zts:
  properties:
    athenz.zts.user_cert_max_timeout: 120
images:
  authorization-proxy: docker.io/tatyano/authorization-proxy:latest # arm64 example
rustfs:
  bucket: my-zms-domains
  accessKey: change-me
  secretKey: change-me
  patchCoreDNS: true
syncer:
  schedule: "*/5 * * * *"
  storageSize: 1Gi
  storageClassName: standard
keycloak:
  adminPassword: change-me
  dbPassword: change-me
vault:
  rootToken: change-me
```

In the `core` phase, use `zms.properties` and `zts.properties` to set Java system properties on the respective server. Each map accepts settings from that server’s properties file and from `athenz.properties`. Set a shared setting in both maps to apply it to both servers. Use lowercase dotted `athenz.*` keys with letters, digits, and single underscores within each segment. The chart converts each key to the server image’s environment variable format (for example, `athenz.graceful_shutdown_timeout` becomes `ATHENZ__GRACEFUL_SHUTDOWN_TIMEOUT`). Use single-token values because the image entrypoint passes them through `JAVA_OPTS`.

`registries.internal` / `external` correspond to the Make variables `DOCKER_REGISTRY` / `DOCKER_REGISTRY_EXTERNAL`; `registries.dockerio` / `quayio` correspond to `DOCKERIO_REGISTRY` / `QUAYIO_REGISTRY`; and `athenzImageTag` corresponds to `ATHENZ_IMAGE_TAG`. Use `images.<basename>` to set a complete image reference for an individual image. You can also change `keycloak.image`, `keycloak.postgresImage`, `rustfs.bucketImage`, `pki.publicKeyImage`, and `hooks.apiImage`. Replace `keycloak.realmJSON` with `--set-file keycloak.realmJSON=path/to/realm.json`.

Set `registries.agentgateway` to mirror `cr.agentgateway.dev`. The gateway uses the upstream OPA `latest-envoy-static` image. By default, Keycloak and OPA in the other phases follow their published `latest` tags. PostgreSQL follows `alpine`, and Envoy follows the latest patch in the upstream manifest’s stable minor series (for example, `v1.34-latest`). The default `imagePullPolicy: Always` resolves a tag each time Kubernetes starts a container. To pick up a new image in a running Deployment or StatefulSet, roll out new Pods. To pin a release, set a full reference such as `keycloak.image: quay.io/keycloak/keycloak:26.5.5` or `images.opa: docker.io/openpolicyagent/opa:0.66.0-static`. OPA 1.x runs the bundled identity provider policies in Rego v0 compatibility mode.

The authorization proxy uses the upstream SIA image `docker.io/athenz/k8s-athenz-sia:latest`. The identity provider still needs the fork image `ghcr.io/ctyano/k8s-athenz-sia:latest` to restore its certificate from the Kubernetes Secret during init. The client also needs the fork because its role certificate request uses the legacy ZTS API. The upstream image's request fails against this showcase's ZTS. The authorizer, authorization Envoy, and authorization webhook need the fork for its authorization HTTP server. To override just one of these images, put its full original image reference in `images` as a quoted key in a values file. A full-reference key takes precedence over the basename key.

The PKI, Crypki, Vault, identity provider and RustFS API hooks run shell scripts with curl and jq in `ghcr.io/athenz-community/athenz-cli:latest`. To use a mirror or another compatible Alpine-based image, set `pki.apiImage` (PKI and Crypki), `hooks.apiImage` (Vault and identity provider), and `rustfs.apiImage` (CoreDNS). The core bootstrap also requires OpenSSL 3 in `pki.apiImage`.

Long-running `athenz-cli` containers in the core, Crypki and workload Deployments start without the `athenz_admin` credential mount. Upgrading these releases replaces existing Pods that had the mount. The chart retains the bootstrap Secret for operations such as registration Jobs on install and upgrade. These Jobs finish and Helm deletes them on success. If a credential was copied from an earlier deployment, removing its mount cannot invalidate that copy.

Set the Vault startup token with `vault.rootToken`. To change the Vault bootstrap or Envoy configuration, use `--set-file vault.bootstrapScript=...` and `--set-file vault.envoyConfig=...`.

Override fields in resources derived from Kustomize with `overrides.<phase>.<Kind>.<name>`. A list value replaces the entire list. For example:

```yaml
overrides:
  core:
    Deployment:
      athenz-ui:
        spec:
          replicas: 2
```

Use `overrides` to adjust individual settings in ConfigMaps or resource requests. To change a container image, use `images.<basename>` because an override would replace the entire container list.

To use externally managed namespaces, set `namespaces.create=false` in every release and provision the namespaces before installation.

## Uninstallation

With Helm configured for the showcase cluster, run these commands from any directory. Uninstall the optional phases first and the selected signer last. Omit releases you did not install.

```sh
helm uninstall athenz-syncer athenz-rustfs athenz-agentgateway athenz-oauth2 athenz-workloads athenz-identityprovider -n athenz
helm uninstall athenz-core -n athenz
# If installed, uninstall athenz-crypki or athenz-vault last.
```

Uninstall `athenz-agentgateway` before its dependencies. It removes its own Keycloak namespace if it created one. A shared Keycloak realm and the ZMS demo domain remain with their services. If you plan to reuse the realm, keep the matching demo user password Secret. To remove the ZTS integration and core-managed gateway credentials, upgrade core with your existing settings and `--set agentgateway.enabled=false` after removing the gateway.

Core removes its managed Secrets and retains the shared `athenz` namespace. Deleting that namespace also deletes the Helm release records stored there. Supplied Secrets remain with their owner. The RustFS pre-delete hook removes its CoreDNS rule. A signer release removes its own namespace when it created it. On older installations the PKI release still owns its original resources.

## License

The chart includes material from Athenz Distribution under the GNU General
Public License, version 3, and Athenz configuration under Apache-2.0.
The chart package includes the [GPLv3](LICENSE) and
[Apache-2.0](licenses/Apache-2.0.txt) texts and the [source notices](NOTICE.md).
See the [Athenz Distribution source revision](files/upstream-source.md) for
the version of the resources and configuration bundled with this chart.
