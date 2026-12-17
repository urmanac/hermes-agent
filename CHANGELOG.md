# Changelog

All notable changes to the hermes-agent chart are recorded here. The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the chart
follows [Semantic Versioning](https://semver.org/). A `v<version>` tag publishes
the chart to `oci://ghcr.io/urmanac/hermes-agent:<version>`.

## [Unreleased]

## [v0.3.0] - 2026-12-16

Chart `0.3.0`.

### Added

- `webapp.auth.oidc.existingSecret`: the Webapp's sign-in through upstream's
  self-hosted OIDC provider (authorization code with PKCE) instead of a
  password. A Secret whose keys are named like the env vars:
  `HERMES_DASHBOARD_OIDC_ISSUER` and `HERMES_DASHBOARD_OIDC_CLIENT_ID`
  (required), `HERMES_DASHBOARD_OIDC_CLIENT_SECRET` and
  `HERMES_DASHBOARD_OIDC_SCOPES` (optional, `optional: true`; with no client
  secret Hermes is a public client). It counts as the sign-in Secret for
  `expose` and a non-loopback public URL. Setting it together with
  `webapp.auth.existingSecret` fails the render. Hermes admits anyone the
  issuer signs in, as its one owner: restrict the client at the IdP.
- `webapp.publicUrl`: written to the managed config as `webapp.public_url`.
  Must be an `http://` or `https://` address with no credentials; a
  non-loopback host needs a sign-in Secret, as `config.webapp.public_url`
  already did; setting both fails the render. `config.webapp.public_url`
  keeps working.
- `webapp.trustedProxies.existingSecret` and `existingSecretKeys` (default
  `[HERMES_WEBAPP_TRUSTED_PROXY]`): the reverse proxy's addresses for
  `dashboard.trusted_proxies`, read from a Secret so no private address is
  kept in values. Each key becomes an env var (`secretKeyRef`, not optional)
  and a `${KEY}` entry in the managed config, which Hermes expands when it
  loads config. While set, `config.dashboard.trusted_proxies` is refused.
- `networkPolicy` (off by default): an ingress NetworkPolicy for the pod.
  `apiServer.from` and `webapp.from` list the peers each port admits; a port
  with no peers gets no rule, so no other pod reaches it. Egress is not
  restricted. With it off, nothing new renders. With `apiServer.from` empty,
  the Helm test hook (a pod calling the API server) is refused too.
- The `webapp.publicUrl`, `oidc` and `trustedProxies` values need
  `webapp.enabled`; set with the switch off, the render fails.

### Changed

- Upstream image `v1.0.0` → `v1.0.6` (`image.tag`), and `appVersion`
  `1.0.0` → `1.0.6`. `kind-smoke.sh` defaults to `v1.0.6` and expects config
  schema 59.
- Upgrade note for `v1.0.6`: its first boot migrates the PVC's
  `config.yaml` from schema 57 (v1.0.0) to 59, one way. The two steps touch
  only `voice.*`: an unset `voice.voice_chat_mode` is pinned to `chained`,
  and a `voice.gpt_live.model` of `gpt-live-1` is removed. `state.db` stays
  at schema 35. A v1.0.0 that later meets the 59 stamp logs that a newer
  Hermes wrote it and does not migrate it. **Take a `hermes backup` before
  upgrading**, and roll back by restoring it, not by reverting the tag.
- With every new value at its default, the render differs from 0.2.0 only in
  the `app.kubernetes.io/version` label (`"1.0.6"`) and the image tag.

### Not yet tested

- No kind run on `v1.0.6` yet, and `kind-smoke.sh` has no OIDC leg (it needs
  an identity provider in the kind cluster). The OIDC, public URL,
  trusted-proxy and NetworkPolicy values are checked by render tests in the
  `validate` job only. kind's default CNI does not enforce NetworkPolicy.

## [v0.2.0] - 2026-12-09

Chart `0.2.0`.

### Added

- License: the chart is Apache-2.0 (`LICENSE`, `NOTICE`, and the
  `org.opencontainers.image.licenses` and `artifacthub.io/license` annotations);
  the package ships both files. The upstream Hermes Agent image it deploys stays
  MIT, Copyright (c) 2025 Nous Research, as `NOTICE` says.
- `.helmignore`: the package leaves out the repository's `.git`, `.github/` and
  `kind-smoke.sh`.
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
- `webapp`: a switch for upstream's Webapp (Hermes Desktop in a browser),
  served by the gateway the pod already runs. **Off by default**: with
  `webapp.enabled: false` the render is byte-identical to the chart without
  the switch. The chart owns `webapp.enabled`, `webapp.host` and
  `webapp.port`: a render guard refuses them under `config.webapp`, on or off,
  so `config` cannot bypass the switch. When on, the chart pins them in the
  managed config (it never sets `public_url`) and `telemetry.shared_metrics.enabled: false`
  unless `config` declares `telemetry`; the managed ConfigMap, mount and
  `HERMES_MANAGED_DIR` now render when `config` is non-empty or the Webapp is
  on. `webapp.expose: false` (default) listens on the pod's loopback, reached
  with `kubectl port-forward` and the session token, no sign-in.
  `webapp.expose: true` listens on 0.0.0.0, adds a `webapp` containerPort and
  a `webapp` port on the existing Service (no second Service), and requires
  `webapp.auth.existingSecret`: a Secret whose `HERMES_DASHBOARD_BASIC_AUTH_*`
  keys feed upstream's username/password sign-in via `secretKeyRef`. Render
  guards refuse `expose` without that Secret; a `config.webapp.public_url`
  whose host is not loopback without that Secret, in either mode (upstream
  exits the whole gateway on it with no sign-in provider); any
  `config.webapp.public_url` with the switch off; and `webapp.port` equal to
  `apiServer.port`. Templates read the `webapp` block defensively, so a 0.1.0
  release upgraded with `--reuse-values` (whose stored values have no
  `webapp` block) renders as Webapp off. Webapp access equals `kubectl exec`
  as the hermes user (README "Webapp").
- The literal-credential guard also refuses `password_hash` keys, so a
  literal `dashboard.basic_auth.password`, `password_hash` or `secret` in
  `config` fails the render.

### Changed

- The README's `HERMES_DASHBOARD=1` / `:9119` dashboard recipe (deprecated
  upstream) is replaced by the "Webapp (off by default)" section.
- `kind-smoke.sh` gains Webapp legs on the same release: off (no 9120
  listener, no `webapp` key), loopback (token-authenticated API through
  port-forward, refused without it or with a foreign `Host`, unreachable from
  another pod), exposed with a generated rehearsal Secret (sign-in required,
  password login through the Service) and back off; the API on 8642 is checked
  unchanged in each.
- The `validate` job checks the Webapp renders (off, loopback, exposed),
  their guards, and that a render with no `webapp` block equals the default
  render.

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
  that the PVC survives an uninstall. **Kind runs (2026-12-09, kind on arm64):**
  a fresh install on `v1.0.0`
  (`sha256:0e964bd756f03328d591d12e5457259fdc494f014defc800dfe36798f9d392a8`),
  an in-place upgrade from `v0.23.5`
  (`sha256:bc79a80fc9cb97521f4380c5d5b2ad88e2469e50fc1d5027339bbb42cc206854`,
  config 54 -> 57, state.db 33 -> 35) and, on the final templates, an
  in-place upgrade from `v0.23.6` (config 56 -> 57, state.db 34 -> 35) all
  passed, each with the Webapp legs. No run has been on amd64.
  `kind-smoke.sh` takes `HERMES_IMAGE` (default `v1.0.0`) and prints the
  digest the node resolved; with `FROM_IMAGE` set it first installs that
  image, seeds a config at `SEED_CONFIG_VERSION` (default 54, v0.23.5's
  schema; 56 for v0.23.6, with `EXPECT_FROM_STATE_VERSION=34`), upgrades in
  place and checks the migration. It also checks that `/v1/models` and
  `/health/detailed` refuse a request without the bearer key, and that every
  file under `/opt/data` is owned by `hermes`.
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

[Unreleased]: https://github.com/urmanac/hermes-agent/compare/v0.2.0...HEAD
[v0.2.0]: https://github.com/urmanac/hermes-agent/compare/v0.1.0...v0.2.0
[v0.1.0]: https://github.com/urmanac/hermes-agent/tree/v0.1.0
