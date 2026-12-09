# hermes-agent — the chudmax Hermes chart

The Hermes chart for Headframe (the chudmax project): our own minimal chart for
the upstream `nousresearch/hermes-agent` image. One Deployment (`Recreate`), a
persistent `HERMES_HOME` volume (`/opt/data`) that outlives the release, an
optional declarative config overlay (upstream's managed scope), and the one
exposed interface: the keyed OpenAI-compatible API server on :8642.
Published from this repo (`urmanac/hermes-agent`): on a `v<semver>` tag, CI
packages and pushes the chart to `ghcr.io/urmanac/hermes-agent` and
cosign-signs it keylessly under the workflow identity. Changes are listed in
[CHANGELOG.md](CHANGELOG.md).
The community Hermes chart is **not** used: it targets 0.8.0 and ships no
LICENSE.

## Direction (recorded 2026-11-27)

This repo publishes a minimal wrapper chart. A later step evaluates adopting
the actively maintained MIT community chart
[`jyje/hermes-agent-helm`](https://github.com/jyje/hermes-agent-helm)
(`oci://ghcr.io/jyje/hermes-agent-helm/hermes-agent`) — mirrored via the flux
mirror into `oci://ghcr.io/urmanac/charts/hermes-agent` — instead of
maintaining a custom Hermes chart long-term. The evaluation must verify the
community chart's PVC posture (this chart keeps the PVC on uninstall since
0.2.0), a declarative config path equivalent to `config` below, and its :8642
bearer-key shape against this chart's contract (README "Which interface do we
expose?").

## The three questions this chart answers (receipts: 2026-11-26, upstream v0.23.4; the default is v1.0.0 since chart 0.2.0)

**1. Does upstream publish a semver-tagged multi-arch image? Yes.** Docker Hub
`nousresearch/hermes-agent` publishes immutable version tags as multi-arch
(amd64+arm64) manifest lists — plus `latest`, `main`, `canary.*`, per-arch and
rc tags. The current default is `v1.0.0` (manifest-list `sha256:0e964bd7…`,
amd64+arm64). History: the 2026-11-26 receipt was `v0.23.4` (= the `stable`
digest at writing, manifest-list `sha256:ef0650d5…`; `-desktop` variant
`sha256:d7f13dd6…`). The chart
consumes the upstream image; nothing is built here. `image.digest` pins exactly when set
(upstream's own deployment recommendation); the default stays the readable tag.
Upstream tag bumps are manual (chart tag + this README).

**2. Which interface do we expose? The OpenAI-compatible API server on 8642.**
`gateway run` + `API_SERVER_ENABLED=true` + `API_SERVER_HOST=0.0.0.0` +
`API_SERVER_KEY` (mandatory upstream for every deployment — the template guard
enforces it here). `GET /health` is the public cheap route — the probes and the
Helm test hook ride it; `/health/detailed` is the authenticated readiness check
(operators, not probes). The **dashboard** (`HERMES_DASHBOARD=1`, :9119) and the
**webapp** (:9120) fail closed on non-loopback binds without an auth provider
(the June 2026 hardening) — off by default here; enable recipes below. The
**TUI/CLI** is interactive-only: `kubectl exec <pod> -- hermes …` (the image's
exec shim drops root callers to UID 10000, so writes land with the right
ownership). The messaging gateway (Telegram etc.) is egress, not an ingress
surface — nothing to expose.

**3. What in HERMES_HOME must be backed up? The whole home minus the
regenerable trio.** `HERMES_HOME` is `/opt/data` in the container
(`~/.hermes` on host installs). **State:** `.env`, `config.yaml`, `SOUL.md`,
`memories/` (USER.md, MEMORY.md), `sessions/` + `state.db` (SQLite, WAL) +
`response_store.db`, `skills/`, `profiles/` (incl. per-profile `.env` and
`gateway_state.json`), `cron/`, `hooks/`, `skins/`, `home/` (per-profile HOME
for tool subprocesses — `.ssh`, `.gitconfig`, skill-CLI credentials),
`plugins/`, `auth.json`. **Regenerable, never backed up:** `cache/` (uv
re-seeds from the image), `installs/` (PM dependency generations re-resolved at
boot against the new image's lock), `logs/` (runtime). The mechanism is
upstream's own: `hermes backup -o <zip>` captures the whole home (profiles,
memory, persona, skills, conversations, scheduled jobs, settings, keys and
logins); `hermes import <zip>` restores it. The declarative `config` overlay is
**not** in the home and not in a backup: it lives in the chart's values, and
the chart re-applies it to every pod, including one on a fresh volume.

## Values

| Value | Default | Notes |
|---|---|---|
| `image.repository` / `tag` / `digest` | `nousresearch/hermes-agent` / `v1.0.0` / `""` | digest wins when set |
| `args` | `["gateway", "run"]` | the compose deployment shape (the main program of the image's s6 `/init`); rendered as container `args` so the image's entrypoint dispatcher stays — k8s `command` would replace it |
| `apiServer.enabled` | `true` | the one Service + the probes render only with it |
| `apiServer.port` | `8642` | Service + containerPort + probes |
| `apiServer.key` | `""` | literal key → chart-created Secret (rehearsals only) |
| `apiServer.existingSecret` / `existingSecretKey` | `""` / `API_SERVER_KEY` | the placement path; wins over `key` |
| `storage.size` / `storageClass` | `2Gi` / `""` | empty class = cluster default (kind: local-path); the PVC is kept on uninstall (below) |
| `resources` | req 500m/1Gi, lim 4Gi | upstream minimums: 1 GB mem, 1 core |
| `terminationGracePeriodSeconds` | `60` | SIGTERM drain (runs persist as `interrupted`) |
| `extraEnv` | `[]` | HERMES_UID/GID, provider keys, CORS, dashboard vars, and the Secret-fed vars that `config` references |
| `config` | `{}` | declarative Hermes config: the managed-scope overlay (a read-only ConfigMap at `/etc/hermes-managed`, `HERMES_MANAGED_DIR`); `${VAR}` refs for credentials; empty renders nothing |
| `securityContext` | `{}` | merged over `seccompProfile: RuntimeDefault` |
| `test.enabled` | `true` | the Helm test hook (`/health` + bearer `/v1/models`) |

A render guard fails the template when `apiServer.enabled` but neither
`apiServer.key` nor `apiServer.existingSecret` is set — the upstream API server
refuses to run without a key, so a silent broken render is worse than a loud one.
A second guard refuses literal credentials in `config` (below).

## Declarative config (`config`, chart 0.2.0)

Hermes has an admin-pinned config layer upstream, the **managed scope**: it
reads `config.yaml` from `$HERMES_MANAGED_DIR` and deep-merges its leaves on
top of `$HERMES_HOME/config.yaml` every time it loads config. The chart
renders `.Values.config` into that file, in a ConfigMap mounted read-only at
`/etc/hermes-managed` (not `/etc/hermes`, which holds image files a directory
mount would shadow), and sets `HERMES_MANAGED_DIR`. The values mirror
`config.yaml`'s own nested shape:

```yaml
config:
  model:
    provider: custom
    default: inkling-2-mini-sq-10
    base_url: http://<engine-service>:8080/v1
    context_length: 262144
    api_key: ${HERMES_MODEL_API_KEY}
extraEnv:
  - name: HERMES_MODEL_API_KEY
    valueFrom:
      secretKeyRef:
        name: <engine-key-secret>
        key: api_key
```

- **Per leaf.** A pinned leaf wins; unpinned siblings stay user-controlled.
  Nothing is written to the PVC, so re-applying is idempotent and a
  `hermes import` never fights it.
- **Credentials are env references.** Hermes expands `${VAR}` in this
  declared config against the container's environment; feed the variable from
  a Secret through `extraEnv`. A ref that is not expanded there (one in the
  PVC's own `config.yaml`, or a declared ref whose variable the container does
  not set) resolves later from `$HERMES_HOME/.env` first and the container's
  environment second, so keep the same name out of `.env`. A render guard
  fails the template when a key whose whole name (case-insensitive) is
  `api_key`/`apikey`, `access_key`, `secret_key`, `private_key`, `token`,
  `secret`, `password` or `credential(s)`, alone or with a `<prefix>_`
  (`openai_api_key`, `bot_token`), holds anything but `${VAR}`, `none` or `""`. An `authorization` key (an HTTP
  header such as an MCP server's `headers.Authorization`) may also hold
  `Bearer ${VAR}`. The error names the key path, never the value. `max_tokens`
  and `tokenizer` are not credential keys. The guard checks these key names; it
  does not detect a secret under any other key name.
- **Changes roll the pod.** A `checksum/config` pod annotation restarts the
  gateway when the declared config changes; a running gateway is not assumed
  to hot-reload the file.
- **The trade-off.** A pinned key cannot be changed from chat or exec:
  `hermes config set` refuses it ("managed by your administrator"), and so
  does a `/model` switch to another model. That is deliberate — the values are
  the source of truth. To change a pinned key, change the values.
- **Empty is inert.** The default `config: {}` renders no ConfigMap, no
  `HERMES_MANAGED_DIR` and no mount, so an existing install upgrades without
  any key becoming pinned.
- **Flux `postBuild.substitute`.** If a Flux Kustomization that applies the
  HelmRelease substitutes variables, it replaces `${HERMES_MODEL_API_KEY}`
  before Helm sees it. Escape it as `$${HERMES_MODEL_API_KEY}` there.

## The PVC is kept (`helm.sh/resource-policy: keep`, chart 0.2.0)

The `HERMES_HOME` PVC carries `helm.sh/resource-policy: keep`. `helm uninstall`
(and any other path that deletes the release, such as a GitOps controller
removing it) leaves the PVC and the agent's data in place, and a reinstall with
the same fullname binds the same claim. To drop the data on purpose, delete
the PVC by hand after the uninstall:

```sh
kubectl -n <ns> delete pvc <fullname>
```

Helm reads the policy from the deployed release's manifest, so a release must
be upgraded to 0.2.0 before an uninstall honours it; a 0.1.0 release still
deletes its PVC on uninstall.

## Deliberate deviations (read before "fixing" the securityContext)

- **No `runAsNonRoot`.** The upstream image is root-then-drop by design: s6
  `/init` runs `stage2-hook.sh` as root (chowns the volume, applies the
  `HERMES_UID`/`HERMES_GID` remap, seeds `.env`/`config.yaml`/`SOUL.md` on
  first boot, syncs skills) and then every supervised service runs as UID
  10000 via `s6-setuidgid`. Forcing `runAsNonRoot: true` breaks the stage2
  window; `capabilities.drop: ALL` breaks chown/setuid. The chart keeps
  `seccompProfile: RuntimeDefault` (mergeable via `securityContext`) and
  `automountServiceAccountToken: false`.
- **No NetworkPolicy rendered by this chart.** Egress (DNS, the model
  providers on the internet) is CNI-dependent guessing — the mcp chart's
  policies cover its own pod; the deployment repo owns the rest.
- **The chart never mounts `$HERMES_HOME/config.yaml`.** Hermes runs config
  migrations against that file and writes timestamped backups next to it — a
  ConfigMap mount would collide. Declarative keys use the managed overlay
  instead (`config`, above); keys the values leave unpinned stay settable
  through `hermes config set` exec.
- **`Recreate`, not `RollingUpdate`** — upstream forbids two gateways on one
  data directory (single-writer SQLite sessions/memory), and the PVC is RWO.

## Recipes

**Configure the model provider** — declaratively, through values (the kind
rehearsal against a mock engine shown):

```sh
helm upgrade --install hermes oci://ghcr.io/urmanac/hermes-agent --version 0.2.0 \
  --set apiServer.existingSecret=<api-key-secret> \
  --set config.model.provider=custom \
  --set config.model.default=mock \
  --set config.model.base_url=http://chudmax-engine:8080/v1 \
  --set config.model.api_key=none
```

Keys the values do not pin can still be set imperatively, and they persist in
`$HERMES_HOME/config.yaml`:

```sh
kubectl exec <pod> -- hermes config set agent.max_turns 77
```

**Backup / restore** (the whole agent):

```sh
kubectl exec <pod> -- hermes backup -o /tmp/agent.zip
kubectl cp <ns>/<pod>:/tmp/agent.zip ./agent.zip
# onto an empty volume (stop the s6 gateway first so state.db has no live holder,
# import with --force over stage2's seeded defaults, then start it back up):
kubectl cp ./agent.zip <ns>/<pod>:/tmp/agent.zip
kubectl exec <pod> -- hermes gateway stop
kubectl exec <pod> -- hermes import /tmp/agent.zip --force
kubectl exec <pod> -- hermes gateway start
kubectl -n <ns> rollout restart deploy <name>
```

**Upgrading the image** (for example `v0.23.5` → `v1.0.0`): the first boot of
the new image migrates `config.yaml` (schema 54 → 57) and `state.db` (33 → 35)
on the PVC, one way. Take a `hermes backup` first; roll back by restoring that
backup, not by reverting the tag. `FROM_IMAGE=… ./kind-smoke.sh` rehearses the
upgrade on kind.

**Dashboard / webapp** (off by default — upstream fails closed without an auth
provider; pick one):

```sh
# username/password (self-hosted):
--set extraEnv[0].name=HERMES_DASHBOARD --set extraEnv[0].value=1
--set extraEnv[1].name=HERMES_DASHBOARD_BASIC_AUTH_USERNAME --set extraEnv[1].value=admin
--set extraEnv[2].name=HERMES_DASHBOARD_BASIC_AUTH_PASSWORD --set extraEnv[2].value=<from-a-Secret-at-placement>
# (9119 dashboard / 9120 webapp; publish via a Service/Gateway at placement)
```

**Reachability:** the mcp chart's default ingress NetworkPolicy admits
same-namespace pods to the ticket server — install this chart into the mcp
release's namespace and hermes reaches `chudmax-mcp:<server-port>` with no
extra configuration. A foreign-namespace install adds the rule via that
chart's `networkPolicy.ingress.extra` passthrough instead.

**HERMES_UID / HERMES_GID:** default runtime UID 10000; local-path-style
provisioners hand the pod an empty dir and stage2 chowns it at boot. To match
a specific owner, pass `extraEnv` entries `HERMES_UID` / `HERMES_GID` (the
stage2 remap runs before services start).

**64K context floor:** hermes enforces it twice — on the main model
(`_enforce_minimum_context`) and on the auxiliary compression model
(`check_compression_model_feasibility`). Against a small local server, set
`config.model.ollama_num_ctx: 65536` and
`config.auxiliary.compression.context_length: 65536` in values (or the same
keys through `hermes config set` when they are not pinned) — the
upstream-sanctioned overrides; the main-model one applies only when the
base_url host is local (loopback, unqualified host, RFC-1918). The kind
rehearsal needs both, and the mock side needs the matching change: the mock
engine in the pinned web image hardcodes `max_context=32768` (no CLI flag, no
env), while hermes' system prompt alone is ~41K tokens — so the rehearsal
starts the mock through a python shim that raises the default to 131,072 and
asserts the window via `/health` (`max_context`). Changing the mock itself is
the web image's concern, not this chart's.

## Why not the community chart?

It targets hermes-agent 0.8.0 (stable at the time of writing: 0.23.4) and ships
no LICENSE — neither is acceptable for a chart that must consume current
upstream images and be published. Our chart is minimal on purpose: the image is upstream's
contract, the interface is one Service, the persistence story is upstream's own
`hermes backup`/`hermes import`.
