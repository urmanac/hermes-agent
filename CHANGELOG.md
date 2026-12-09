# Changelog

All notable changes to the hermes-agent chart are recorded here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the chart
follows [Semantic Versioning](https://semver.org/). A `v<version>` tag publishes
the chart to `oci://ghcr.io/urmanac/hermes-agent:<version>`.

## [Unreleased]

Chart `0.2.0`.

### Added

- `config`: declarative Hermes configuration through upstream's managed scope.
  The map renders as `config.yaml` into a ConfigMap mounted read-only at
  `/etc/hermes-managed`, selected with `HERMES_MANAGED_DIR`. Hermes overlays it
  on `$HERMES_HOME/config.yaml` every time it loads config: a pinned leaf wins,
  unpinned siblings stay user-controlled, and `hermes config set` refuses a
  pinned key. Nothing is written to the PVC. The pod rolls when the declared
  config changes (`checksum/config` pod annotation). The default is `{}`, which
  renders no ConfigMap, no `HERMES_MANAGED_DIR` and no mount.
- A render guard for credential key names in `config`. A key whose whole
  name (case-insensitive) is `api_key`/`apikey`, `access_key`, `secret_key`,
  `private_key`, `token`, `secret`, `password` or `credential(s)`, alone or
  with a `<prefix>_`, must hold a `${ENV_VAR}` reference (fed from a Secret via
  `extraEnv`), `none` or the empty string; an `authorization` key (an HTTP
  header) may also hold `Bearer ${ENV_VAR}`. The error names the key path and
  never the value. Keys that only contain such a word, such as `max_tokens` or
  `tokenizer`, are not checked, and a secret under any other key name is not
  caught.
- The PVC carries `helm.sh/resource-policy: keep`. `helm uninstall` (and any
  other path that deletes the release) leaves the PVC and the agent's data in
  place; a reinstall with the same name binds it again. Delete the PVC by hand
  to drop the data.

### Changed

- Upstream image `v0.23.4` → `v1.0.0` (`image.tag`), and `appVersion`
  `0.23.4` → `1.0.0`.
- Upgrade note for `v1.0.0`: its first boot migrates the PVC one way —
  `config.yaml` schema 54 → 57 and `state.db` schema 33 → 35. Stage2 keeps a
  copy of the old `config.yaml` and `.env` under `/opt/data/backups/config/`,
  but that is not a rollback path. Take a `hermes backup` before upgrading,
  and roll back by restoring it, not by reverting the tag.
- The default render (`config: {}`) differs from 0.1.0 in exactly three
  places: the `app.kubernetes.io/version` label on every object (`"1.0.0"`),
  the container image tag (`v1.0.0`), and the PVC's
  `helm.sh/resource-policy: keep` annotation. The chart sets no chart-version
  label, so nothing else moves.
- Upgrade note: the PVC annotation applies on the next upgrade, and Helm reads
  it from the release manifest, so a release upgraded to 0.2.0 keeps its PVC
  on a later uninstall. A 0.1.0 release that is uninstalled before the upgrade
  still deletes its PVC.
- The README documents the `config` value, its trade-off (a pinned key cannot
  be changed from chat or exec), the managed overlay in place of a mounted
  `config.yaml`, and the PVC keep policy.
- `kind-smoke.sh` installs with declared config instead of exec-time
  `hermes config set` calls and is written to check that the overlay is
  effective, pinned, not written to the PVC, rolled by a values change, and
  that the PVC survives an uninstall. **The kind run is pending:** the managed
  scope has been exercised in local container tests, not yet on a cluster.
  `kind-smoke.sh` now takes `HERMES_IMAGE` (default `v1.0.0`) and prints the
  digest the node resolved; with `FROM_IMAGE` set it first installs that
  image, seeds a schema-54 config, upgrades in place and checks the
  migration. It also checks that `/v1/models` and `/health/detailed` refuse a
  request without the bearer key, and that every file under `/opt/data` is
  owned by `hermes`. Run `kind-smoke.sh` against this tree (once plain, once
  with `FROM_IMAGE=nousresearch/hermes-agent:v0.23.5`) before the `v0.2.0` tag, then retitle
  this section `[v0.2.0] - <date>` and add its compare link (`publish` asserts
  the tag equals `Chart.yaml`'s version).
- The `validate` job also checks the pins: `image.tag` is `v<appVersion>`
  and shaped `vX.Y.Z`, `kind-smoke.sh` defaults to the same image, the
  rendered `app.kubernetes.io/version` label equals `appVersion`, and this file
  has an entry for the chart version.

## [v0.1.0] - 2026-11-28

### Added

- Initial chart: one `Recreate` Deployment of the upstream
  `nousresearch/hermes-agent` image (`v0.23.4`), a persistent `HERMES_HOME`
  volume at `/opt/data`, and the keyed OpenAI-compatible API server on `:8642`
  behind one Service. No Kubernetes API token, no RBAC, no host mounts.
- The publish workflow: chart-only validation, then on a `v<semver>` tag a
  push to `oci://ghcr.io/urmanac/hermes-agent` with a keyless cosign
  signature and verification.

[Unreleased]: https://github.com/urmanac/hermes-agent/compare/v0.1.0...HEAD
[v0.1.0]: https://github.com/urmanac/hermes-agent/tree/v0.1.0
