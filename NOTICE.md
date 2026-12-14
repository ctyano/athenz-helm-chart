# License and source notices

This chart derives from the Helm showcase originally bundled in
[Athenz Distribution](https://github.com/athenz-community/athenz-distribution)
under the GNU General Public License, version 3. The license text is in
[LICENSE](LICENSE).

The core ZMS and ZTS ConfigMaps include configurations adapted from the
[Athenz ZMS examples](https://github.com/AthenZ/athenz/tree/HEAD/docker/zms/conf)
and [Athenz ZTS examples](https://github.com/AthenZ/athenz/tree/HEAD/docker/zts/conf).
The included Athenz material is distributed under
[Apache-2.0](licenses/Apache-2.0.txt).

The chart was imported on 2026-10-28 and adapted for standalone releases by
ctyano. The standalone chart maintains its Helm templates, phase orchestration,
values, and Vault bootstrap script. Its sync workflow renders the upstream
Kustomize resources for Helm and copies the shared Keycloak realm and Vault
Envoy configuration.

The [sync workflow](https://github.com/ctyano/athenz-helm-chart/blob/HEAD/.github/workflows/sync-athenz-distribution.yaml)
automatically records the exact upstream revision in the packaged
[source reference](files/upstream-source.md) when bundled files change.
That revision also pins the identity provider policy submodule.
