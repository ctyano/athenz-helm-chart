# License and source notices

This chart includes material from the
[Athenz Distribution Helm chart](https://github.com/athenz-community/athenz-distribution/tree/d097a98c0465b5a6ee41f3323fab33c54e8a7e80/charts/athenz-showcase)
under the GNU General Public License, version 3. The license text is in
[LICENSE](LICENSE).

The core ZMS and ZTS ConfigMaps include configurations adapted from the
[Athenz ZMS examples](https://github.com/AthenZ/athenz/tree/v1.12.54/docker/zms/conf)
and [Athenz ZTS examples](https://github.com/AthenZ/athenz/tree/v1.12.54/docker/zts/conf).
The included Athenz material is distributed under
[Apache-2.0](licenses/Apache-2.0.txt).

The chart was imported on 2026-10-28 and adapted for standalone releases by
ctyano. The standalone chart maintains its Helm templates, phase orchestration,
values, and Vault bootstrap script. Its sync workflow renders the upstream
Kustomize resources for Helm and copies the shared Keycloak realm and Vault
Envoy configuration.

The packaged [upstream source reference](files/upstream-source.md) identifies
the source revision for those generated and copied files. That revision also
pins the identity provider policy submodule. The
[sync workflow](https://github.com/ctyano/athenz-helm-chart/blob/main/.github/workflows/sync-athenz-distribution.yaml)
contains the rendering steps and the adjustments made for Helm-managed resources.
