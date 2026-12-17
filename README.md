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

## The three questions this chart answers (receipts: 2026-11-26, upstream v0.23.4; the default is v1.0.6 since chart 0.3.0)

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
(operators, not probes). The **Webapp** (:9120, served by the same gateway
process) is an optional second surface, off by default (`webapp`, below). The
older **dashboard** (`HERMES_DASHBOARD=1`, :9119) is deprecated upstream and
not wired by the chart. The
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
| `image.repository` / `tag` / `digest` | `nousresearch/hermes-agent` / `v1.0.6` / `""` | digest wins when set |
| `args` | `["gateway", "run"]` | the compose deployment shape (the main program of the image's s6 `/init`); rendered as container `args` so the image's entrypoint dispatcher stays — k8s `command` would replace it |
| `apiServer.enabled` | `true` | the one Service + the probes render only with it |
| `apiServer.port` | `8642` | Service + containerPort + probes |
| `apiServer.key` | `""` | literal key → chart-created Secret (rehearsals only) |
| `apiServer.existingSecret` / `existingSecretKey` | `""` / `API_SERVER_KEY` | the placement path; wins over `key` |
| `storage.size` / `storageClass` | `2Gi` / `""` | empty class = cluster default (kind: local-path); the PVC is kept on uninstall (below) |
| `resources` | req 500m/1Gi, lim 4Gi | upstream minimums: 1 GB mem, 1 core |
| `terminationGracePeriodSeconds` | `60` | SIGTERM drain (runs persist as `interrupted`) |
| `extraEnv` | `[]` | HERMES_UID/GID, provider keys, CORS, and the Secret-fed vars that `config` references |
| `config` | `{}` | declarative Hermes config: the managed-scope overlay (a read-only ConfigMap at `/etc/hermes-managed`, `HERMES_MANAGED_DIR`); `${VAR}` refs for credentials; empty renders nothing |
| `webapp.enabled` | `false` | the Webapp switch; off renders nothing new (README "Webapp"); the chart owns `webapp.enabled`/`host`/`port`, so `config.webapp` may not set them |
| `webapp.port` | `9120` | the Webapp listener's port in the pod; must differ from `apiServer.port` |
| `webapp.expose` | `false` | `false`: 127.0.0.1, port-forward only, no sign-in page (API clients with the session token); `true`: 0.0.0.0, a `webapp` port on the Service, sign-in required |
| `webapp.auth.existingSecret` | `""` | Secret with the `HERMES_DASHBOARD_BASIC_AUTH_*` keys (username/password sign-in); a sign-in Secret is required when `expose` or with a non-loopback public URL; ignored otherwise |
| `webapp.auth.oidc.existingSecret` | `""` | Secret with the `HERMES_DASHBOARD_OIDC_*` keys (self-hosted OIDC sign-in, chart 0.3.0); the other sign-in Secret; not both |
| `webapp.publicUrl` | `""` | written to `webapp.public_url`: where a reverse proxy serves the Webapp; non-loopback needs a sign-in Secret |
| `webapp.trustedProxies.existingSecret` / `existingSecretKeys` | `""` / `[HERMES_WEBAPP_TRUSTED_PROXY]` | the proxy's addresses for `dashboard.trusted_proxies`, one Secret key each |
| `networkPolicy.enabled` / `apiServer.from` / `webapp.from` | `false` / `[]` / `[]` | an ingress NetworkPolicy; each port admits only its listed peers (README "NetworkPolicy") |
| `securityContext` | `{}` | merged over `seccompProfile: RuntimeDefault` |
| `test.enabled` | `true` | the Helm test hook (`/health` + bearer `/v1/models`) |

A render guard fails the template when `apiServer.enabled` but neither
`apiServer.key` nor `apiServer.existingSecret` is set — the upstream API server
refuses to run without a key, so a silent broken render is worse than a loud one.
A second guard refuses literal credentials in `config` (below). The Webapp
guards refuse `webapp.expose` without a sign-in Secret, both sign-in Secrets
at once, the chart-owned keys under `config.webapp`, a non-loopback public URL
without a sign-in Secret, and `webapp.port` equal to `apiServer.port` (below).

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
  `secret`, `password`, `password_hash` or `credential(s)`, alone or with a `<prefix>_`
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

## Webapp (off by default)

The Webapp is Hermes Desktop in a browser. The gateway this pod already runs
(`gateway run`) serves it on its own listener when the config key
`webapp.enabled` is true: same container, same process, no new image (the
bundle ships in the upstream image). The chart switch is `webapp.enabled`;
it is **off by default** and an install that leaves it off renders exactly
what it rendered before the switch existed.

**Access to the Webapp equals `kubectl exec` as the hermes user.** Whoever is
in gets a shell in the pod as UID 10000, can read and replace `config.yaml`,
reveal and write `.env`, download a backup zip (which includes `.env` and
`auth.json`), and add MCP servers, plugins and messaging channels. Keys the
chart pins in the managed config cannot be changed from it; everything else
under `/opt/data` can. Turn it on for ad-hoc work, not as a standing service.

The chart owns `webapp.enabled`, `webapp.host` and `webapp.port`. A render
guard refuses them under `config.webapp`, whether the switch is on or off, so
`config` cannot start a listener behind the switch's back (someone with
`kubectl exec` can still edit the PVC's `config.yaml`; that is the same access
the Webapp grants). When on, the chart pins them in the managed config:
`webapp.enabled: true`, `webapp.host` (127.0.0.1 or 0.0.0.0, from `expose`)
and `webapp.port`. It also pins
`telemetry.shared_metrics.enabled: false` unless `config` declares a
`telemetry` block itself, so a consent click in Desktop's first-run screen
cannot start uploads from the pod. The API server on 8642 is a separate
listener and does not change.

### Two modes

| | `expose: false` (loopback) | `expose: true` |
|---|---|---|
| Listens on | `127.0.0.1:<port>` in the pod | `0.0.0.0:<port>` |
| Reached by | `kubectl port-forward` only; other pods and Services cannot reach a loopback socket | port-forward, or other pods through the chart's Service (port `webapp`) |
| Sign-in | none, and no browser path through port-forward; API clients send the session token in `/opt/data/webapp/session-token` | required upstream (no off switch): username/password from `webapp.auth.existingSecret`, or OIDC from `webapp.auth.oidc.existingSecret` |
| Other protection | requests with a non-loopback `Host` header get 400 | the `Host` check is skipped on 0.0.0.0; only the sign-in protects it |
| containerPort / Service port | none | `webapp` on both |

`expose: true` without a sign-in Secret fails the render: upstream
refuses to serve a non-loopback Webapp without a sign-in provider (the gateway
keeps running, the Webapp does not). The chart never adds a second Service:
one named like `<release>-webapp` would inject `*_WEBAPP_SERVICE_*` variables
into the pod. With `expose: true` and no NetworkPolicy, any pod that can reach
the Service reaches the sign-in page; `networkPolicy` (below) restricts it. Upstream documents username/password sign-in for
trusted networks only; do not publish it to the internet.

### The sign-in Secret

Keys are named like the env vars and read with `secretKeyRef` (the same
pattern as any other Secret-fed variable). `HERMES_DASHBOARD_BASIC_AUTH_USERNAME`
is required. Give either `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD` (plaintext,
hashed in memory at start; it wins if both are present) or
`HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH` (`scrypt$...`, as
`hermes webapp password` writes it). Add `HERMES_DASHBOARD_BASIC_AUTH_SECRET`
(random); without it, every restart ends every session. The Secret is used
only when sign-in is on: `expose: true`, or a non-loopback
`config.webapp.public_url` (below). In plain loopback mode upstream has no
sign-in gate and refuses password login, so the Secret's env is injected but
ignored.

```sh
kubectl -n <ns> create secret generic hermes-webapp-auth \
  --from-literal=HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin \
  --from-literal=HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="$(openssl rand -hex 16)" \
  --from-literal=HERMES_DASHBOARD_BASIC_AUTH_SECRET="$(openssl rand -base64 32)"
# read the password back when you need it:
kubectl -n <ns> get secret hermes-webapp-auth \
  -o jsonpath='{.data.HERMES_DASHBOARD_BASIC_AUTH_PASSWORD}' | base64 -d; echo
```

Literal sign-in values in `config` (`dashboard.basic_auth.password`,
`password_hash`, `secret`) are refused by the credential guard; use the Secret.

### Turning it on

Helm values, loopback (no Secret needed):

```yaml
webapp:
  enabled: true
```

Helm values, exposed with sign-in:

```yaml
webapp:
  enabled: true
  expose: true
  auth:
    existingSecret: hermes-webapp-auth
```

The same through a Flux `HelmRelease`:

```yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: hermes
  namespace: <ns>
spec:
  # chart / chartRef as in your existing release
  values:
    webapp:
      enabled: true      # false (the default) turns it back off
      expose: true       # omit for loopback / port-forward only
      auth:
        existingSecret: hermes-webapp-auth
```

A change rolls the pod (the managed config's `checksum/config`).

### Reaching it

```sh
kubectl -n <ns> port-forward deploy/<name> 19120:9120
```

Local port 19120 avoids Desktop's own 9120 on the same laptop.

- **Exposed mode.** Open `http://127.0.0.1:19120` in a browser and sign in
  with the Secret's username and password. Other pods reach it at
  `http://<name>.<ns>.svc:9120`.
- **Loopback mode.** A browser has no supported way in through port-forward:
  there is no sign-in page, upstream refuses password login on a loopback
  Webapp, and the one-use launch link is refused (below). For a browser, use
  exposed mode. The credential is the session token, for API clients, read
  with exec (it is a credential: do not paste it into chat or logs):

  ```sh
  kubectl -n <ns> exec deploy/<name> -- cat /opt/data/webapp/session-token
  ```

  API clients send it as the `X-Hermes-Session-Token` header. The token is
  replaced by `hermes webapp --sign-out` and whenever the Webapp listener fails
  to start, so a saved copy can go stale. The one-use link that
  `hermes webapp --no-open` prints does not work through port-forward (upstream
  accepts it only from a connection owned by the hermes user; port-forwarded
  connections are not).

**Desktop as a Remote machine.** Settings, Machines, Add connection, Remote
machine, Gateway URL `http://127.0.0.1:19120` (through the port-forward).
In exposed mode choose **Sign in**. In loopback mode choose **Session token**
and paste the token file's contents; this path matches upstream's code but
has not been tested end to end with this chart (untested).

### Rotating the password

Update the Secret, then restart the pod: the env is read at container start.

```sh
kubectl -n <ns> create secret generic hermes-webapp-auth --dry-run=client -o yaml \
  --from-literal=HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin \
  --from-literal=HERMES_DASHBOARD_BASIC_AUTH_PASSWORD="$(openssl rand -hex 16)" \
  --from-literal=HERMES_DASHBOARD_BASIC_AUTH_SECRET="$(openssl rand -base64 32)" \
  | kubectl apply -f -
kubectl -n <ns> rollout restart deploy/<name>
```

A changed password (or secret) ends existing sessions.

### Signing in with OIDC (chart 0.3.0)

Upstream's self-hosted provider is a plain OIDC relying party: it reads
`<issuer>/.well-known/openid-configuration`, sends the browser to the
issuer with PKCE (S256), and verifies the ID token against the issuer's keys.
With no client secret it is a public client. Register a client at the IdP
with the redirect URI `<webapp.publicUrl>/auth/callback`. Native apps sign
in through the gateway, which brokers them (RFC 8252, a loopback redirect to
the app), so the IdP sees only that one redirect URI. Whether a given mobile
app offers this path for a self-hosted provider is up to the app.

```sh
kubectl -n <ns> create secret generic hermes-oidc \
  --from-literal=HERMES_DASHBOARD_OIDC_ISSUER=https://id.example.com \
  --from-literal=HERMES_DASHBOARD_OIDC_CLIENT_ID=<client id>
# add HERMES_DASHBOARD_OIDC_CLIENT_SECRET for a confidential client,
# HERMES_DASHBOARD_OIDC_SCOPES to change "openid profile email"
```

```yaml
webapp:
  enabled: true
  expose: true
  publicUrl: https://hermes.example.com
  auth:
    oidc:
      existingSecret: hermes-oidc
```

**Hermes admits everyone the issuer signs in, and each of them acts as
Hermes's one owner** (chats, memory, terminal). Restrict the client to the
right people at the IdP (an allowed group). The pod must reach the issuer
over HTTPS to fetch its discovery document and keys. Sessions survive a pod
restart: the browser credential and the native apps' tokens are kept under
`/opt/data/webapp/` on the PVC, and the OIDC tokens are the issuer's own.
`hermes webapp --sign-out` (exec) ends every session.

### Behind a reverse proxy: `publicUrl` and `trustedProxies`

Hermes honours `X-Forwarded-For` and `X-Forwarded-Proto` only from loopback
and the addresses in `dashboard.trusted_proxies`. Behind an in-cluster proxy
(Traefik, nginx) list the address the proxy's connections come from, as an
exact IP or a narrow CIDR; a range that also covers ordinary pods lets them
forge those headers. The chart reads them from a Secret, one key per
address, so a private address never lands in values:

```sh
kubectl -n <ns> create secret generic hermes-webapp-proxy \
  --from-literal=HERMES_WEBAPP_TRUSTED_PROXY=<proxy address>
```

```yaml
webapp:
  trustedProxies:
    existingSecret: hermes-webapp-proxy
    # existingSecretKeys: [HERMES_WEBAPP_TRUSTED_PROXY, ANOTHER_KEY]
```

Each key becomes an env var and a `${KEY}` entry in the managed config's
`dashboard.trusted_proxies`; Hermes expands it when it loads config. A key
missing from the Secret stops the pod from starting. With a wrong address
the forwarded headers are ignored (Hermes logs its trusted proxies at
start). A proxy on the host network may connect from the node's address or
from the node's address on the pod network, depending on the CNI; the
Webapp's access log shows which.

### NetworkPolicy (chart 0.3.0)

```yaml
networkPolicy:
  enabled: true
  webapp:
    from:
      - namespaceSelector:
          matchLabels:
            kubernetes.io/metadata.name: ingress
        podSelector:
          matchLabels:
            app.kubernetes.io/name: traefik
  apiServer:
    from: []   # no rule: no other pod reaches the API server
```

One ingress policy selects the Hermes pod. A port with peers admits only
them; a port without gets no rule. Egress is not restricted. Two things
depend on the CNI and should be checked on your cluster: the kubelet's
probes (on `apiServer.port`) come from the node, and a proxy on the host
network is not an ordinary pod. Most CNIs admit a node's own traffic to its
pods; some match a host-network pod by its node address. `kubectl
port-forward` is not affected. The Helm test hook's pod calls the API server from another
pod, so `helm test` fails while `apiServer.from` admits nothing; list a peer
for it, or run the test with the policy off.

### `public_url` through `config`

`webapp.publicUrl` (above) is the value to use. You may instead set
`config.webapp.public_url` yourself (not both), with one hard edge upstream: a
`public_url` whose host is not loopback turns sign-in on even on a loopback
bind, and with no sign-in provider the **whole gateway exits** (status 78),
API server and messaging included, not just the Webapp. So the chart refuses
the render for a public URL whose host is not `localhost`, `127.0.0.1` or
`[::1]` unless a sign-in Secret is set, in either mode. A provider
configured some other way (in the PVC's `config.yaml`, or an OAuth plugin) is
invisible to the chart; set the Secret anyway, or leave `public_url` unset.
`config.webapp.public_url` with `webapp.enabled: false` is refused too.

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
- **No Flagger Canary, for now** — a Canary runs a second Deployment from the
  same pod spec, so two gateways would share one claim and one Telegram token.
  Canary support is later work.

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

## License

This chart is licensed under the [Apache License 2.0](LICENSE); see
[NOTICE](NOTICE). Copyright 2026 The Urmanac Authors.

The chart contains no upstream code. The `nousresearch/hermes-agent` image it
deploys is pulled from upstream at install time. Hermes Agent itself is MIT
(Copyright (c) 2025 Nous Research), and curl, in the Helm test hook's
`curlimages/curl` image, is under the curl license. Each image also bundles
other third-party software (for example s6-overlay and Chromium in the Hermes
image) under their own licenses; the chart does not redistribute either image.
