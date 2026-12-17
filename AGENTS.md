# athenz-helm-chart repository instructions

This repository distributes the standalone `athenz-distribution` Helm chart for the Athenz Kubernetes showcases. The chart lives at the repository root. Run local Helm commands from there and pass `.` as the chart path.

## Source map

| Area | Source |
| --- | --- |
| Installation, phase order, and uninstallation | [README.md](README.md) |
| Chart metadata, values, and packaging exclusions | [Chart.yaml](Chart.yaml), [values.yaml](values.yaml), [.helmignore](.helmignore) |
| Resource rendering, image resolution, and lifecycle hooks | [templates/](templates/) |
| Kustomize-derived resources grouped by phase and component | [files/manifests/](files/manifests/) |
| Bundled Keycloak realm and Vault scripts and configuration | [files/keycloak/](files/keycloak/), [files/vault/](files/vault/) |
| Upstream rendering and the automated sync PR | [.github/workflows/sync-athenz-distribution.yaml](.github/workflows/sync-athenz-distribution.yaml) |
| Standalone CI and its required `build` check | [.github/workflows/helm-lint.yaml](.github/workflows/helm-lint.yaml) |

## Synchronizing with athenz-distribution

- Trace shared resource changes to Kustomize under `../athenz-distribution/kubernetes/`. Follow the component mapping and rendering steps in the sync workflow. For local comparisons, use a disposable checkout at the requested upstream ref or commit, initialize the identity provider policy submodule, and record the commit.
- Keep the chart's phase orchestration, hooks, values, and Vault bootstrap script in this repository. For bootstrap and readiness changes, compare the phase order with the equivalent distribution Make targets and its `test-kubernetes.yaml` workflow.

## Chart conventions

- Check `git status --short` before editing and preserve existing changes in both checkouts. Use `rg` for local discovery. Trace changes from the phase and values through the template and into the rendered resources.
- Keep phase orchestration, Helm hooks, and overrides in `templates/` and `values.yaml`. Check install, upgrade, and uninstall behavior when changing hooks or namespace ownership. The documented setup uses one release per phase in the `default` namespace.
- Name new Kubernetes resources for their component or purpose. Prefix Helm named templates with the chart name (`athenz-distribution.`) and use `athenz-<phase>` in release examples. Preserve existing credential Secret names on upgrade.
- Keep alternate certificate signers and the ZMS Domain Syncer opt-in. Switch the core release to `zts.changeLogStore=s3` after the initial sync succeeds.
- Preserve the `images` precedence of full original reference, basename, then registry and tag defaults. Confirm image compatibility with the selected `athenzImageTag` when a change depends on an Athenz version. Overrides under `overrides.<phase>.<Kind>.<name>` merge maps and replace lists.

## Editing and action boundaries

- Check `git status --short` first and preserve existing changes, including untracked files and local edits in the upstream checkout
- Use short branch names without slashes or hyphens, such as `agents`
- Check the destination and scope before triggering CI with publication enabled, pushing images, or publishing releases. Keep Git and publication actions within the user's request

## Validation and handoff

- Run `helm lint . --strict --set phase=<phase>` and inspect `helm template` output for affected phases and values. For changes shared across phases, run the full lint matrix in the standalone workflow, including the Crypki, Vault, and S3 variants of `core`. Check packaged contents in a temporary directory when changing chart metadata or asset paths.
- Use a disposable kind cluster for integration tests and verify the active Kubernetes context before installing or uninstalling. The RustFS hooks can modify CoreDNS in `kube-system`. Uninstalling a release that owns a namespace can delete that namespace and its contents.
- Keep real credentials, generated private keys, and rendered Secret data out of diffs, logs, and artifacts. Use generated showcase material for local tests. Keep Git and publication actions within the requested scope.
- Write durable repository instructions in English. Update the README when phases, commands, requirements, or defaults change. State the working directory and prerequisites for command examples.
- Run `git diff --check` and review the final diff, including new files that Git does not show by default. Report the affected phases and any source ref used. Distinguish local rendering, integration tests, and CI results.
