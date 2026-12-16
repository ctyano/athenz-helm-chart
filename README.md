# Athenz Kubernetes showcase Helm chart

This chart installs the Kubernetes setups described in [`SHOWCASES_KUBERNETES.md`](https://github.com/athenz-community/athenz-distribution/blob/main/docs/SHOWCASES_KUBERNETES.md) and [`SHOWCASES_USERAUTH_KUBERNETES.md`](https://github.com/athenz-community/athenz-distribution/blob/main/docs/SHOWCASES_USERAUTH_KUBERNETES.md) with Helm. It bundles the Kustomize resources and configuration in the chart, and uses Helm hook Jobs to create certificates, register Athenz resources, and create the RustFS bucket. No long-running operator is required.

Install Helm releases in the `default` namespace so their release records remain outside the `athenz`, `crypki`, and `keycloak` namespaces created by the chart. Each phase uses `--wait` and proceeds after the previous phase's Pods or hook Jobs finish. A cluster and `helm` are required. Creating a KinD cluster and loading local images are outside the scope of this chart.

## Installation

Run the following commands from the repository root. Add the same `-f my-values.yaml` to every command to share registry and storage settings across phases.

### Basic setup

```sh
helm upgrade --install showcase-pki . -n default --set phase=pki --wait --timeout 15m
helm upgrade --install showcase-core . -n default --set phase=core --wait --timeout 15m
helm upgrade --install showcase-identityprovider . -n default --set phase=identityprovider --wait --timeout 15m
helm upgrade --install showcase-workloads . -n default --set phase=workloads --wait --timeout 15m
```

For the ZTS policy bundle showcase, add `--set athenzImageTag=v1.12.52` to
the Helm commands for `showcase-core`, `showcase-identityprovider`, and
`showcase-workloads`. You can also use a newer Athenz image tag. Once the
core and client workload are ready, deploy and test the gRPC authorizer
from the root of an `athenz-distribution` checkout.
[ZTS policy bundle showcase](https://github.com/athenz-community/athenz-distribution/blob/main/kubernetes/athenz-grpc-authorizer/README.md)

### Start with core using existing certificates

You can install `core` as the first Helm release when the `athenz` namespace and the following Kubernetes Secrets already exist. This example uses the default ZTS keystore signer and ZMS change log store. Provision the Secrets with your existing certificate and Secret management tools, or create them from PEM files as shown below.

| Secret in `athenz` | Required data keys |
| --- | --- |
| `athenz-cacert` | `ca.cert.pem` (trusted CA bundle) |
| `athenz-zms-keys` | `zms.private.pem` |
| `athenz-zms-certs` | `zms.cert.pem` |
| `athenz-zts-keys` | `zts.private.pem`, `zts.public.pem`, `ca.private.pem` (ZTS signing CA key) |
| `athenz-zts-certs` | `zts.cert.pem` |
| `athenz-ui-keys` | `ui.private.pem`, `ui.public.pem`, `ui.cert.pem` |
| `athenz-admin-keys` | `athenz_admin.private.pem`, `athenz_admin.cert.pem` (client credentials used by ZTS initialization) |

Use matching PEM key pairs for each identity. You can derive the public keys with OpenSSL, for example by running `openssl pkey -in zts.private.pem -pubout -out zts.public.pem` in the prepared ZTS key directory. With the default configuration, the certificate common names are `sys.auth.zms`, `sys.auth.zts`, `sys.auth.webui` and `user.athenz_admin`. Include the service names used by clients and probes in the server certificates’ DNS SANs (for example, `athenz-zms-server.athenz`, `athenz-zts-server.athenz` and `athenz-ui.athenz`). Include the trusted issuers for the initial service certificates and ZTS-issued certificates in `athenz-cacert/ca.cert.pem`. The ZTS truststore imports every certificate in this PEM file. If one CA issues both, a single certificate suffices. The keystore signer selects the certificate in this same bundle that matches `ca.private.pem`. If multiple certificates share the signing key, place the intended ZTS issuer last among the matches.

When upgrading an existing keystore installation, verify that the bundle includes the current ZTS issuer before upgrading `core`. Upgrade `core` before removing legacy CA entries from externally managed Secrets so that replacement Pods use the new projection.

For file-based provisioning, prepare a private directory outside the checkout with one subdirectory per Secret. Put only the files listed for that Secret in its subdirectory, using the exact data key as the filename. From the chart root, with `kubectl` configured for the target cluster, run the following for a new namespace and Secrets. Skip this step for resources already provisioned.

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

From the chart root, install the release in `default` and check its workloads in `athenz`:

```sh
helm upgrade --install showcase-core . -n default --set phase=core --wait --timeout 15m
kubectl -n athenz get deployments,statefulsets
```

The namespace and supplied Secrets remain under their existing ownership when the core release is upgraded or uninstalled. If you later add bootstrap phases such as `identityprovider` or `workloads`, also provision their service keys and the `showcase-pki` ServiceAccount and RBAC used by their hooks. Those resources are normally created by the PKI phase. See [PKI Secrets](templates/pki.yaml) and [bootstrap RBAC](templates/pki-public-keys.yaml).

### Choose the certificate issuer

Set `zts.certSigner` in a shared values file for the PKI and core releases. With `keystore`, PKI prepares the local CA and ZTS mounts its signing key. With `crypki` or `vault`, PKI prepares the leaf private keys, and the backend phase signs their CSRs and publishes its CA certificate before core starts. The SoftHSM or Vault PKI holds the issuer key. Choose the issuer before the initial PKI install. Changing an established issuer requires migrating trust and reissuing certificates. For upgrades from an older chart, upgrade any installed Crypki and core releases first so they use the new Secret projections. Then upgrade PKI with the signer already in use. Helm release history can still contain previously provisioned keys.

Crypki uses a separate CA for its server and client TLS handshake. The chart generates this CA only to issue the TLS pair for each endpoint and stores only its public certificate. To supply those credentials yourself, set `crypki.tls.existing=true` in the shared values file. Provide `ca.crt`, `server.crt`, `server.key`, `client.crt` and `client.key` in `crypki.tls.serverSecret` in namespace `crypki`, and `ca.crt`, `client.crt` and `client.key` in `crypki.tls.clientSecret` in namespace `athenz`. The Crypki readiness probe uses the client credentials. For core-first installs with an external signer, omit `ca.private.pem`, supply the backend-issued leaf certificates and CA bundle, and provision the Crypki client Secret or the Secret named by `vault.appRoleSecret` with keys `role_id` and `secret_id` before installing core.

### Crypki and user authentication

For a new installation, install Crypki before Athenz. The `crypki` phase's hook Job waits for Crypki to become ready and then re-signs the Athenz certificates.

```sh
helm upgrade --install showcase-pki . -n default --set phase=pki --set zts.certSigner=crypki --wait --timeout 15m
helm upgrade --install showcase-crypki . -n default --set phase=crypki --wait --timeout 15m
helm upgrade --install showcase-core . -n default --set phase=core --set zts.certSigner=crypki --wait --timeout 15m
helm upgrade --install showcase-oauth2 . -n default --set phase=oauth2 --wait --timeout 15m
```

For the full setup, also install `showcase-identityprovider` and `showcase-workloads` from the basic setup after `showcase-core`. The `oauth2` phase installs Dex, Envoy, Keycloak, and a Postgres sidecar, then registers Keycloak's external users in Athenz. The original showcase realm is bundled with Keycloak.

### ZMS Domain Syncer

```sh
helm upgrade --install showcase-pki . -n default --set phase=pki --wait --timeout 15m
helm upgrade --install showcase-core . -n default --set phase=core --wait --timeout 15m
helm upgrade --install showcase-rustfs . -n default --set phase=rustfs --wait --timeout 15m
helm upgrade --install showcase-syncer . -n default --set phase=syncer --wait --timeout 15m
helm upgrade showcase-core . -n default --reuse-values --set zts.changeLogStore=s3 --wait --timeout 15m
```

The `rustfs` phase adds a virtual hosted-style S3 rewrite rule to CoreDNS and creates a bucket in RustFS. The `syncer` phase creates a PVC and CronJob, then runs an initial sync Job using the same Pod definition. After the initial sync succeeds, the final `helm upgrade` switches ZTS to the S3 change log store. Without `syncer`, ZTS continues to fetch data directly from ZMS.

### Vault certificate signing

```sh
helm upgrade --install showcase-pki . -n default --set phase=pki --set zts.certSigner=vault --wait --timeout 15m
helm upgrade --install showcase-vault . -n default --set phase=vault --wait --timeout 15m
helm upgrade --install showcase-core . -n default --set phase=core --set zts.certSigner=vault --wait --timeout 15m
helm upgrade --install showcase-identityprovider . -n default --set phase=identityprovider --wait --timeout 15m
helm upgrade --install showcase-workloads . -n default --set phase=workloads --wait --timeout 15m
```

After Vault becomes ready, the `vault` phase stores AppRole credentials in a Secret and re-signs Athenz certificates with Vault PKI. You can also install the `oauth2` phase after `core` if needed. This setup uses the same development Vault as the existing Vault showcase.

## Phases and execution order

| `phase` | Corresponding Make target | Work completed by the phase |
| --- | --- | --- |
| `pki` | `generate-certificates` | Create CA, key, and certificate Secrets; derive public keys |
| `crypki` | `deploy-kubernetes-crypki-softhsm` / `use-kubernetes-crypki-softhsm` | Wait for the Crypki Deployment; re-sign certificates |
| `vault` | `deploy-kubernetes-vault` / `use-kubernetes-vault` | Prepare the Vault Deployment and AppRole; re-sign certificates |
| `core` | `deploy-kubernetes-athenz` | Prepare DB, ZMS, ZTS, CLI, and UI |
| `identityprovider` | `deploy-kubernetes-athenz-identityprovider` | Register Athenz resources and create the attestation Secret before installation |
| `workloads` | `deploy-kubernetes-athenz-workloads` | Register Athenz services, roles, and policies before installation |
| `oauth2` | `deploy-kubernetes-athenz-oauth2` | Register external Keycloak users before installation |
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

By default, Keycloak and OPA follow their published `latest` tags. PostgreSQL follows `alpine`, and Envoy follows the latest patch in the upstream manifest’s stable minor series (for example, `v1.34-latest`). The default `imagePullPolicy: Always` resolves a tag each time Kubernetes starts a container. To pick up a new image in a running Deployment or StatefulSet, roll out new Pods. To pin a release, set a full reference such as `keycloak.image: quay.io/keycloak/keycloak:26.5.5` or `images.opa: docker.io/openpolicyagent/opa:0.66.0-static`. OPA 1.x runs the bundled identity provider policies in Rego v0 compatibility mode.

The authorization proxy uses the upstream SIA image `docker.io/athenz/k8s-athenz-sia:latest`. The identity provider still needs the fork image `ghcr.io/ctyano/k8s-athenz-sia:latest` to restore its certificate from the Kubernetes Secret during init. The client also needs the fork because its role certificate request uses the legacy ZTS API. The upstream image's request fails against this showcase's ZTS. The authorizer, authorization Envoy, and authorization webhook need the fork for its authorization HTTP server. To override just one of these images, put its full original image reference in `images` as a quoted key in a values file. A full-reference key takes precedence over the basename key.

The PKI, Crypki, Vault, identity provider and RustFS API hooks run shell scripts with curl and jq in `ghcr.io/athenz-community/athenz-cli:latest`. To use a mirror or another compatible Alpine-based image, set `pki.apiImage` (PKI and Crypki), `hooks.apiImage` (Vault and identity provider), and `rustfs.apiImage` (CoreDNS). Existing overrides of these values must provide the shell utilities, curl and jq.

Long-running `athenz-cli` containers in the core, Crypki and workload Deployments start without the `athenz_admin` credential mount. Upgrading these releases replaces existing Pods that had the mount. The chart retains the bootstrap Secret for operations such as registration Jobs on install and upgrade. These Jobs finish and Helm deletes them on success. If a credential was copied from an earlier deployment, removing its mount cannot invalidate that copy.

Set the Vault startup token with `vault.rootToken`. To change the Vault bootstrap or Envoy configuration, use `--set-file vault.bootstrapScript=...` and `--set-file vault.envoyConfig=...`.

To use an existing `rustfs-credentials` Secret, set `rustfs.createCredentialsSecret=false`.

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

To install into existing namespaces, set `namespaces.create=false` in every phase. To use existing Secrets, set `pki.existing=true` and prepare the Secrets and public keys named in `pki.yaml` beforehand. The backend signing Jobs read the leaf keys from `showcase-pki`. With Crypki, provision the transport Secrets described above.

## Uninstallation

Uninstall the releases in reverse order. The `showcase-rustfs` pre-delete hook removes the CoreDNS rule it added. Uninstalling `showcase-pki` last also deletes the `athenz` and `crypki` namespaces created by this chart.

```sh
helm uninstall showcase-syncer showcase-rustfs showcase-oauth2 showcase-workloads showcase-identityprovider showcase-core showcase-crypki showcase-vault -n default
helm uninstall showcase-pki -n default
```

Omit release names that do not exist. Uninstalling `showcase-vault` also deletes the Vault namespace. With `namespaces.create=false`, existing namespaces remain.

## License

The chart includes material from Athenz Distribution under the GNU General
Public License, version 3, and Athenz configuration under Apache-2.0.
The chart package includes the [GPLv3](LICENSE) and
[Apache-2.0](licenses/Apache-2.0.txt) texts and the [source notices](NOTICE.md).

## CI validation

[helm-lint.yaml](.github/workflows/helm-lint.yaml) runs `helm lint --strict` for every phase and the Crypki, Vault, and S3 core variants on pushes and pull requests to `main`. Its `build` job satisfies the required GitHub status check.

This chart's Secrets are stored in Kubernetes and in Helm release history. The default Keycloak password and RustFS credentials are the same test values as in the original showcase; change them through values on shared clusters. The `rustfs` CoreDNS change requires access to the ConfigMap and Deployment in `kube-system`. The `syncer` PVC requires a StorageClass that supports dynamic provisioning.

## Upstream synchronization

The sync workflow checks the default branch of `athenz-community/athenz-distribution` daily at 06:00 JST (21:00 UTC). To run it on demand, select **Sync chart from athenz-distribution** in the Actions tab and run it on the chart repository's default branch. [Sync workflow](.github/workflows/sync-athenz-distribution.yaml)

The workflow renders the upstream [Kustomize configurations](https://github.com/athenz-community/athenz-distribution/tree/HEAD/kubernetes) into `files/manifests/`, including the authorizer policy ConfigMaps and the pinned identity provider policy submodule. It also copies the shared Keycloak realm and Vault Envoy configuration. Helm templates, values, Secrets, namespaces, and the Vault bootstrap script are managed by this chart.

Every scheduled run validates the generated chart with the same strict Helm lint and CLI credential mount checks as the required `build` job. When the generated files or shared assets change, the workflow records the source revision in `files/upstream-source.md` and opens or updates one PR on `automation/sync-athenz-distribution`.

With the default `GITHUB_TOKEN`, enable **Allow GitHub Actions to create and approve pull requests** under **Settings → Actions → General → Workflow permissions**. For an open sync PR, the sync workflow dispatches **Validate Helm chart** on the sync branch, checks the commit SHA and waits for the build to pass. The schedule can finish unattended even when GitHub requests approval for the separate `pull_request` event.

If you configure the optional `UPSTREAM_SYNC_TOKEN` Actions secret, the PR event starts validation automatically. Use a fine-grained personal access token with **Contents** and **Pull requests** read and write access to this repository. [GitHub Actions settings](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository#preventing-github-actions-from-creating-or-approving-pull-requests) · [Workflow triggers](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow#triggering-a-workflow-from-a-workflow)
