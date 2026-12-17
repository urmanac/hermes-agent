#!/usr/bin/env bash
# The phase-9 kind rehearsal: the whole proof in one script.
#
# What it proves (the card's bar):
#   1. the hermes-agent chart installs on kind against the mock engine —
#      three releases in ONE namespace: this repo's chart (local) plus the
#      engine + mcp charts from urmanac/chudmax-mcp CLONED AT THE PIN
#      (MCP_PIN — the phase-10 seed base; the established clone-at-pin
#      pattern);
#   2. the model-provider config is DECLARED in values (`config`, upstream's
#      managed scope): effective in the pod, refused by `hermes config set`
#      (pinned), never written to the PVC, and a values change rolls the pod
#      (checksum/config) with the new value live;
#   3. the HERMES_HOME PVC survives a pod delete (state read back);
#   4. the PVC survives `helm uninstall` (helm.sh/resource-policy: keep);
#   5. hermes backup -> a fresh PVC -> hermes import restores the whole agent
#      (state AND exec-set, unpinned config) onto an empty volume, while the
#      declared config is back on the fresh volume with no import at all;
#   6. a chat completion through the hermes Service returns the mock engine's
#      scripted turn (hermes -> engine Service -> EndpointSlice -> bridge);
#   7. the mcp chart's default ingress NetworkPolicy admits hermes (the
#      same-namespace rule) — a 200 from the hermes pod to the mcp POD IP
#      (the Service has no endpoints pre-artifact — the phase-6 lesson);
#   8. the API contract: /health is public, /v1/models and /health/detailed
#      refuse a request without the bearer key (401);
#   9. every file under /opt/data is owned by hermes;
#  10. with FROM_IMAGE set: an in-place upgrade from FROM_IMAGE to
#      HERMES_IMAGE on the same PVC migrates a schema-54 config.yaml to 57
#      (keys kept, a backup written, the migration logged) and state.db to 35;
#  11. the Webapp switch on the same release: off by default (no 9120
#      listener, no webapp key), loopback (token-authenticated API through
#      port-forward, refused without the token or with a foreign Host,
#      unreachable from another pod), exposed with a basic-auth Secret
#      (sign-in required through the Service, password login works), and off
#      again; the API on 8642 answers the same in every mode.
#
# The hermes image: HERMES_IMAGE (repo:tag, default below) is what the
# release runs; the receipt prints the digest the node resolved for it, so it
# names exactly what was tested. FROM_IMAGE (repo:tag, optional) adds the upgrade leg:
#   FROM_IMAGE=nousresearch/hermes-agent:v0.23.5 ./kind-smoke.sh
# From v0.23.6, say what it starts at:
#   FROM_IMAGE=nousresearch/hermes-agent:v0.23.6 SEED_CONFIG_VERSION=56 \
#     EXPECT_FROM_STATE_VERSION=34 ./kind-smoke.sh
#
# Other images: the two mcp pod images build from the PINNED CLONE's Dockerfiles
# (the same bytes the phase-10 tag publishes); the mock-engine web image is
# PULLED from ghcr.io/urmanac/chudmax/web:0.1.0 (published by urmanac/chudmax-web,
# public since the phase-10 flip). After the first chudmax-mcp publish, both
# mcp images could equally be pulled — build-from-clone kept so this script
# works before that tag lands. CI runs the chart-only validate job; this
# script runs manually (or as a later CI job) — it needs docker + kind + the
# public packages.
#
# Honest framing (printed below): the "engine" is the phase-6 mock (the web
# image's --engine mock, outside kind on the docker bridge) — NOT the real
# engine.
#
# Debugging lessons inherited from phases 5/6 (do not remove):
#   - every curl prints its http_code (-w) and surfaces errors (-sS);
#   - a probe against the bridge mock carries the Host header (a bare-IP
#     probe reads as the guard's 403, not a network failure);
#   - one-shot probe pods are read via kubectl logs, never the attach stream;
#   - assert on logs/HTTP answers, never pod status alone (kindnet enforces
#     NetworkPolicy since kind v0.24 — a blocked pod and a waiting pod look
#     identical on status).
set -euo pipefail

CLUSTER="${CLUSTER:-chudmax-phase9}"
RUNNER_TEMP="${RUNNER_TEMP:-/tmp}"
NS="chudmax"
KEY="phase9-kind-rehearsal-key-not-a-secret"
HERMES_IMAGE="${HERMES_IMAGE:-nousresearch/hermes-agent:v1.0.6}"
FROM_IMAGE="${FROM_IMAGE:-}"
WEB_IMAGE="ghcr.io/urmanac/chudmax/web:0.1.0"        # published by urmanac/chudmax-web, public post-flip
# The mock's published port: the script probes it on 127.0.0.1 and kind reaches it
# at the bridge gateway (the engine EndpointSlice). Override it when the host
# already has a listener on 8080.
MOCK_HOST_PORT="${MOCK_HOST_PORT:-8080}"
MCP_REPO="${MCP_REPO:-https://github.com/urmanac/chudmax-mcp}"
MCP_PIN="${MCP_PIN:-58b26885d4575c50c0ea25810994e35fea65de2b}"  # the phase-10 seed base (PR #10 merge)
HERE="$(cd "$(dirname "$0")" && pwd)"
MARKER="phase9-restore-proof-marker"
ENGINE_URL="http://chudmax-engine:8080/v1"
# The declared model-provider config (chart >= 0.2.0: `config`, the managed
# scope). `mock` is the mock engine's model name. The mock advertises model id
# anthropic/claude-opus-4.6, whose registry window is 32,768 — below hermes'
# 64,000 floor (_enforce_minimum_context, agent_init.py). model.ollama_num_ctx
# is the upstream-sanctioned override for LOCAL servers, and the unqualified
# host here (chudmax-engine, no dots) is local by definition — so
# max(32,768, 65,536) clears the floor. Second 64K guard, same model id: the
# auxiliary compression model defaults to the main model and inherits the
# compressor's 32,768 window (check_compression_model_feasibility,
# conversation_compression.py); the config override short-circuits detection.
# api_key=none passes the chart's literal-credential guard.
HERMES_CONFIG=(
  --set config.model.provider=custom
  --set config.model.default=mock
  --set "config.model.base_url=${ENGINE_URL}"
  --set config.model.ollama_num_ctx=65536
  --set config.model.api_key=none
  --set config.auxiliary.compression.context_length=65536
)
# The image the release runs, as chart values (repo:tag refs only). The first
# install runs FROM_IMAGE when it is set; the upgrade leg moves it to
# HERMES_IMAGE, and every later install/upgrade keeps HERMES_IMAGE.
FIRST_IMAGE="${FROM_IMAGE:-$HERMES_IMAGE}"
for img in "$HERMES_IMAGE" "$FIRST_IMAGE"; do
  case "${img##*/}" in
    *:*) ;;
    *) echo "[phase9-smoke] image refs must be repo:tag (got ${img})" >&2; exit 2 ;;
  esac
done
HERMES_IMAGE_ARGS=(--set "image.repository=${HERMES_IMAGE%:*}" --set "image.tag=${HERMES_IMAGE##*:}")
FIRST_IMAGE_ARGS=(--set "image.repository=${FIRST_IMAGE%:*}" --set "image.tag=${FIRST_IMAGE##*:}")

say() { echo "[phase9-smoke] $*"; }
receipt() { say "RECEIPT: $*"; }

hermes_pod() {
  kubectl -n "$NS" get pod -l app.kubernetes.io/name=hermes-agent \
    --field-selector=status.phase=Running \
    -o jsonpath='{.items[0].metadata.name}'
}

# kubectl exec with a retry (CI receipt, run #6): a pod can be Initialized
# before its container exists — the first exec raced the container's start
# ("unable to upgrade connection: container not found"). Retry ONLY the
# connection-race errors; a real command failure (an import refusal, a config
# rejection) surfaces IMMEDIATELY with its message so the receipt shows it.
hexec() {
  local attempt err=/tmp/hexec.err
  for attempt in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if kubectl -n "$NS" exec "$@" 2>"$err"; then return 0; fi
    if ! grep -qE 'unable to upgrade connection|container not found|error dialing backend|did not complete successfully' "$err"; then
      cat "$err" >&2
      return 1
    fi
    say "exec raced the container's start (attempt $attempt) — retrying in 5s"
    sleep 5
  done
  cat "$err" >&2
  say "exec did not succeed in 12 attempts — the pod's state:"
  kubectl -n "$NS" get pod -l app.kubernetes.io/name=hermes-agent -o wide || true
  kubectl -n "$NS" get pod -l app.kubernetes.io/name=hermes-agent \
    -o jsonpath='{range .items[*]}{.status.containerStatuses[*].lastState.terminated.message}{"\n"}{end}' || true
  kubectl -n "$NS" get events --sort-by=.lastTimestamp | tail -25 || true
  kubectl -n "$NS" describe pod -l app.kubernetes.io/name=hermes-agent || true
  exit 1
}

# Ownership precaution: stage2 chowns the volume at boot, so a root-owned file
# under /opt/data can only come from a root exec. The hermes exec shim drops
# `hermes ...` to the hermes user (docker/hermes-exec-shim.sh); this catches
# anything that slipped past it.
assert_hermes_owned() {
  local stray
  stray=$(hexec deploy/hermes -- find /opt/data -xdev ! -user hermes -print)
  if [ -n "$stray" ]; then
    say "files under /opt/data not owned by hermes (${1}):"; echo "$stray"; exit 1
  fi
  receipt "every file under /opt/data is owned by hermes (${1})"
}

# ---------- 0. cluster + bridge gateway ----------
say "cluster: $(kubectl config current-context)"
# The kind network's IPv4 gateway (docker may list the IPv6 IPAM block first —
# grep for an IPv4-shaped gateway; never a hardcoded fallback).
GW=$(docker network inspect kind | python3 -c "
import json,sys
cfg=json.load(sys.stdin)[0]['IPAM']['Config']
print(next(c['Gateway'] for c in cfg if c.get('Gateway','').count('.')==3))")
say "docker bridge gateway: $GW"

# ---------- 1. images: the node pre-warm + the mcp pod's two, podman-first ----------
# CI receipts (runs #1 and #2, at the v0.23.4 pin; history): the docker-daemon
# intermediary fails both ways — the manifest LIST fails `kind load
# docker-image` (ctr's --all-platforms import hits the arm64 blob the daemon
# never pulled: "content digest sha256:2223ae…: not found"), and the per-arch
# tag `v0.23.4-amd64` was NOT pullable (per-arch tags exist for rc/canary
# builds; a final release publishes only list tags).
# The node's containerd resolves multi-arch lists natively — the production path:
# crictl pre-pull, with the kubelet's own pull (pullPolicy: IfNotPresent) as the
# fallback when crictl is unavailable. The receipt names the digest the node
# resolved (repoDigests: the manifest-list digest for a list tag).
prewarm() {
  local img="$1" digest
  say "pre-warming the node's containerd store with the upstream image (${img})..."
  if docker exec "${CLUSTER}-control-plane" crictl pull "$img"; then
    digest=$(docker exec "${CLUSTER}-control-plane" crictl inspecti -o json "$img" \
      | python3 -c 'import json,sys; print(" ".join(json.load(sys.stdin)["status"].get("repoDigests") or ["<none>"]))') \
      || digest="<unreadable>"
    receipt "node pre-pulled ${img} via crictl (multi-arch resolved natively): ${digest}"
  else
    say "crictl pre-pull of ${img} failed — the kubelet will pull at schedule time (IfNotPresent); no digest receipt"
  fi
}
[ -z "$FROM_IMAGE" ] || prewarm "$FROM_IMAGE"
prewarm "$HERMES_IMAGE"
docker exec "${CLUSTER}-control-plane" crictl images | grep hermes-agent || say "the image is NOT in the node's store yet"

say "building the mcp pod's images with podman (the chart-default tags)..."
# The phase-6 pbuild: parallel jobs pull base images from shared anonymous
# buckets and a pull can fail transiently (podman exits 125) — retry, then die.
pbuild() {
  local tag="$1" file="$2" ctx="$3" attempt
  for attempt in 1 2 3; do
    if podman build -q -t "$tag" -f "$file" "$ctx"; then return 0; fi
    say "build of $tag failed (attempt $attempt) — retrying after a pause"
    sleep $((attempt * 20))
  done
  say "the build of $tag failed three times"; exit 1
}
say "cloning urmanac/chudmax-mcp at the pin (${MCP_PIN}) for the mcp chart + pod images..."
MCP="$RUNNER_TEMP/chudmax-mcp"
git init -q "$MCP" 2>/dev/null || true
git -C "$MCP" fetch -q --depth 1 "$MCP_REPO" "$MCP_PIN"
git -C "$MCP" checkout -q FETCH_HEAD
say "checked out: $(git -C "$MCP" rev-parse HEAD)"
pbuild ghcr.io/urmanac/chudmax/fetcher:0.1.0 "$MCP/k8s/image/Dockerfile" "$MCP/k8s"
pbuild ghcr.io/urmanac/chudmax/tickets-mcp:0.1.0 "$MCP/k8s/tickets-mcp/Dockerfile" "$MCP/k8s/tickets-mcp"
for img in ghcr.io/urmanac/chudmax/fetcher:0.1.0 ghcr.io/urmanac/chudmax/tickets-mcp:0.1.0; do
  # A UNIQUE archive per image (CI receipt run #4): reusing one path makes the
  # second podman save APPEND to the existing docker-archive — podman refuses:
  # "docker-archive doesn't support modifying existing images" (exit 125).
  tar="/tmp/$(printf '%s' "$img" | tr '/:' '__').tar"
  podman save --format docker-archive -o "$tar" "$img"
  docker load --input "$tar" >/dev/null
  # The phase-6 proven route: load the SAME archive via image-archive
  # (`kind load docker-image` re-saves through docker and ctr rejects it).
  kind load image-archive "$tar" --name "$CLUSTER"
  # Disk hygiene: the archives are ~GB-class; the node's create-stage failure
  # window (runc snapshot prep) tightens with every stray copy.
  rm -f "$tar"
done
receipt "mcp pod images built (podman) and loaded (the phase-6 image-archive route)"

# ---------- 2. the mock engine OUTSIDE kind on the bridge (the published web image) ----------
say "pulling the published web image (${WEB_IMAGE}) for the bridge mock engine..."
podman pull -q "$WEB_IMAGE"
podman save --format docker-archive -o /tmp/web.tar "$WEB_IMAGE"
docker load --input /tmp/web.tar >/dev/null
rm -f /tmp/web.tar
docker rm -f hermes-mock-engine >/dev/null 2>&1 || true
# The mock's window: the web image's MockEngine hardcodes max_context=32768 at this pin
# (serve/server.py constructs it with no CLI flag, no env knob) — but hermes'
# own system prompt is ~41K tokens, so NOTHING fits that window and every turn
# 400s (run #16). Shim the default up to 128K: a python -c wrapper patches
# MockEngine.__init__'s default, then calls the module's main() with the same
# args the image entrypoint would get. Rehearsal-only — the image is untouched.
MOCK_SHIM='import sys
import serve.server as s
_orig = s.MockEngine.__init__
def _patched(self, tokenizer, script, max_context=131072, delay_s=0.0, cycle=False):
    _orig(self, tokenizer, script, max_context=max_context, delay_s=delay_s, cycle=cycle)
s.MockEngine.__init__ = _patched
sys.exit(s.main(["--engine", "mock", "--host", "0.0.0.0", "--port", "8080"]))'
docker run -d --name hermes-mock-engine --network kind -p "${MOCK_HOST_PORT}:8080" \
  -e STRATA_ALLOWED_HOSTS="chudmax-engine,chudmax-engine.chudmax.svc,chudmax-engine.chudmax.svc.cluster.local,localhost,127.0.0.1" \
  --entrypoint python ghcr.io/urmanac/chudmax/web:0.1.0 -c "$MOCK_SHIM" >/dev/null
code=""
for _ in $(seq 1 60); do
  code=$(curl -s -o /dev/null -m 2 -w '%{http_code}' \
    -H 'Host: chudmax-engine' "http://127.0.0.1:${MOCK_HOST_PORT}/health" || true)
  [ "$code" = "200" ] && break
  sleep 1
done
[ "$code" = "200" ] || { docker logs hermes-mock-engine; exit 1; }
# /health carries max_context (serve/server.py's health handler): assert the shim
# took, so the window is a receipted fact before hermes ever calls the mock.
MOCK_CTX=$(curl -s -H 'Host: chudmax-engine' "http://127.0.0.1:${MOCK_HOST_PORT}/health" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("max_context", 0))')
[ "${MOCK_CTX:-0}" -ge 65536 ] || { say "mock window still ${MOCK_CTX} - the shim did not take"; docker logs hermes-mock-engine; exit 1; }
receipt "mock engine live on the bridge gateway (${GW}:${MOCK_HOST_PORT}), window ${MOCK_CTX} tokens"

# ---------- 3. three releases, ONE namespace (charts consumed read-only) ----------
kubectl create namespace "$NS" || true
helm install engine "$MCP/k8s/umbrella/chudmax/subcharts/chudmax-engine" -n "$NS" \
  --set fullnameOverride=chudmax-engine \
  --set endpoint.host="$GW" --set endpoint.port="$MOCK_HOST_PORT"
helm install mcp "$MCP/k8s/chart/chudmax-mcp" -n "$NS" --set fullnameOverride=chudmax-mcp
helm install hermes "$HERE" -n "$NS" "${FIRST_IMAGE_ARGS[@]}" \
  --set fullnameOverride=hermes --set apiServer.key="$KEY" "${HERMES_CONFIG[@]}"
if kubectl -n "$NS" wait --for=condition=initialized pod -l app.kubernetes.io/name=hermes-agent --timeout=180s; then
  :
else
  # Diagnose, then retry longer: a slow kubelet image pull (the crictl pre-pull
  # fallback path) can eat the first window; a stuck pod names itself here.
  say "the initialized wait timed out once — the state:"
  kubectl -n "$NS" get pods -o wide || true
  kubectl -n "$NS" get pvc || true
  kubectl -n "$NS" get events --sort-by=.lastTimestamp | tail -25 || true
  if ! kubectl -n "$NS" wait --for=condition=initialized pod -l app.kubernetes.io/name=hermes-agent --timeout=300s; then
    kubectl -n "$NS" describe pod -l app.kubernetes.io/name=hermes-agent || true
    exit 1
  fi
  say "initialized on the extended wait"
fi
# kubectl wait --for=condition=initialized returns instantly for a pod with NO
# initContainers — even while the container is still ContainerCreating (the
# f15cd4c race: the first exec hit "container not found"). hexec's retries
# paper over that per-command; the poll below fixes it at the root. s6's
# stage2-hook.sh seeds SOUL.md on first boot (seed_one, AFTER config.yaml and
# the .env/API-key machinery — docker/stage2-hook.sh L499-501 at v1.0.0), so
# its existence proves stage2's seeding finished: volume chowned, config.yaml
# in place. (The config migration, L715, runs later in stage2; the upgrade leg
# waits on the rollout, whose startup probe needs the gateway, not on this.)
# On later boots (pod delete, fresh-PVC restore) the file already exists — the
# poll passes on the first successful exec.
say "waiting for s6 stage2 to seed SOUL.md (the boot-complete signal)..."
SEEDED=""
for _ in $(seq 1 60); do
  if kubectl -n "$NS" exec deploy/hermes -- test -f /opt/data/SOUL.md >/dev/null 2>&1; then
    SEEDED=1; break
  fi
  sleep 5
done
[ "$SEEDED" = "1" ] || {
  say "SOUL.md never appeared - stage2 did not finish in 300s"
  kubectl -n "$NS" get pods -o wide || true
  kubectl -n "$NS" logs deploy/hermes --tail=100 || true
  exit 1
}
receipt "s6 stage2 boot complete (SOUL.md seeded, config.yaml in place)"

# ---------- 3a. (FROM_IMAGE only) the in-place upgrade on the same PVC ----------
# The first boot of a newer image migrates HERMES_HOME forward, one way: stage2
# runs scripts/docker_config_migrate.py (docker/stage2-hook.sh L715 at v1.0.0)
# after seeding and before the gateway, which backs up config.yaml and .env to
# /opt/data/backups/config/<name>.pre-docker-migrate.<stamp>
# (hermes_cli/config_backups.py L72) and logs "[config-migrate] Migrating
# config schema <old> -> <new>; backups: ..." (docker_config_migrate.py
# L84-87); the gateway's first state.db open moves schema_version
# (persistence/sqlite/_schema_ddl.py SCHEMA_VERSION). Rehearsal values only;
# key checks print names, never values.
EXPECT_CONFIG_VERSION="${EXPECT_CONFIG_VERSION:-59}"  # v1.0.6 (v1.0.0: 57, hermes_cli/config_defaults.py)
EXPECT_STATE_VERSION="${EXPECT_STATE_VERSION:-35}"    # v1.0.0 and v1.0.6: persistence/sqlite/_schema_ddl.py
EXPECT_FROM_STATE_VERSION="${EXPECT_FROM_STATE_VERSION:-33}"  # v0.23.5: _schema_ddl.py L74
# The config schema the seed stamps: FROM_IMAGE's own (54 for v0.23.5, 56 for v0.23.6).
SEED_CONFIG_VERSION="${SEED_CONFIG_VERSION:-54}"
case "$SEED_CONFIG_VERSION" in *[!0-9]*|"") say "SEED_CONFIG_VERSION must be a number"; exit 1;; esac
HPY=/opt/hermes/.venv/bin/python
# As the hermes user (the image's own drop, /command is not on exec's PATH),
# so nothing the leg writes under /opt/data is root-owned.
hpy() { hexec deploy/hermes -- /command/s6-setuidgid hermes "$HPY" -c "$1"; }
# Never fails: the gateway may still be creating or migrating state.db (no
# table or row yet, or locked), and a failed read would trip set -e mid-poll.
STATE_VER_PY='import os,sqlite3
p="/opt/data/state.db"
if not os.path.exists(p): print("absent"); raise SystemExit(0)
try:
    c=sqlite3.connect("file:"+p+"?mode=ro", uri=True)
    r=c.execute("SELECT version FROM schema_version LIMIT 1").fetchone()
    print("absent" if r is None else r[0])
except sqlite3.Error:
    print("unreadable")'
# The seed: stamp SEED_CONFIG_VERSION (FROM_IMAGE's schema) and the keys the cluster's PVC config
# carries — model.api_key, model.context_length, a model.base_url the managed
# overlay must keep shadowing, and an MCP server whose header is a ${ENV} ref.
# The migration's save drops every leaf the managed scope pins
# (_strip_managed_keys_for_save, hermes_cli/config.py, same at v0.23.5): here
# HERMES_CONFIG pins model.api_key and model.base_url, so those two must leave
# the PVC (logged "managed setting(s) were not saved"); the unpinned keys stay.
# shellcheck disable=SC2016  # the ${...} ref is YAML content, not shell
SEED_PY='from ruamel.yaml import YAML
p="/opt/data/config.yaml"
y=YAML()
with open(p) as f: c=y.load(f) or {}
c["_config_version"]='"${SEED_CONFIG_VERSION}"'
if not isinstance(c.get("model"), dict): c["model"]={}
c["model"]["api_key"]="kind-rehearsal-not-a-secret"
c["model"]["context_length"]=131072
c["model"]["base_url"]="http://pvc-value-shadowed-by-managed:8080/v1"
if not isinstance(c.get("mcp_servers"), dict): c["mcp_servers"]={}
c["mcp_servers"]["smoke-mcp"]={"url": "http://chudmax-mcp:8080/mcp",
    "headers": {"Authorization": "Bearer ${KIND_SMOKE_MCP_TOKEN}"}}
with open(p, "w") as f: y.dump(c, f)'
# shellcheck disable=SC2016
KEYS_PY='from ruamel.yaml import YAML
with open("/opt/data/config.yaml") as f: c=YAML(typ="safe").load(f) or {}
m=c.get("model") if isinstance(c.get("model"), dict) else {}
s=(c.get("mcp_servers") or {}).get("smoke-mcp") or {}
h=s.get("headers") or {}
print("config_version", c.get("_config_version"))
print("model.context_length", "present" if "context_length" in m else "MISSING")
for k in ("api_key", "base_url"):  # pinned by HERMES_CONFIG
    print("model."+k, "on-pvc" if k in m else "not-on-pvc")
print("mcp_servers.smoke-mcp", "present" if s else "MISSING")
print("mcp_servers.smoke-mcp.headers.Authorization",
      "ref-kept" if h.get("Authorization") == "Bearer ${KIND_SMOKE_MCP_TOKEN}" else "MISSING-or-changed")
print("mcp_servers.smoke-mcp.enabled", "DISABLED" if s.get("enabled") is False else "not-disabled")'
# Backups keep config.yaml's mode: inside a container hermes skips its own
# chmod 600 (hermes_cli/config.py _secure_file, hermes_constants.py
# _container_or_chmod_skipped), and stage2 sets config.yaml to 640
# (docker/stage2-hook.sh L413). Assert the copy (it holds model.api_key) is
# hermes-owned and not world-readable, and print its mode.
BAK_PY='import glob,os,pwd
b=sorted(glob.glob("/opt/data/backups/config/config.yaml.pre-docker-migrate.*"))
if not b: print("no pre-docker-migrate backup"); raise SystemExit(1)
bad=0
for f in b:
    st=os.stat(f); mode=st.st_mode & 0o777; owner=pwd.getpwuid(st.st_uid).pw_name
    print(os.path.basename(f), oct(mode), owner)
    bad |= bool(mode & 0o007) or owner != "hermes"
raise SystemExit(1 if bad else 0)'
# After the leg: take the seed back out, so the later steps (backup, restore,
# chat) run the same agent with or without FROM_IMAGE. An emptied mapping is
# deleted, not dumped: ruamel's round-trip writes an empty map that kept its
# comments as "model:\n  # ...\n{}", which no YAML parser reads back.
UNSEED_PY='from ruamel.yaml import YAML
p="/opt/data/config.yaml"
y=YAML()
with open(p) as f: c=y.load(f) or {}
m=c.get("model")
if isinstance(m, dict):
    for k in ("api_key", "context_length", "base_url"): m.pop(k, None)
    if not m: del c["model"]
s=c.get("mcp_servers")
if isinstance(s, dict):
    s.pop("smoke-mcp", None)
    if not s: del c["mcp_servers"]
with open(p, "w") as f: y.dump(c, f)'
if [ -n "$FROM_IMAGE" ]; then
  say "upgrade leg: ${FROM_IMAGE} -> ${HERMES_IMAGE} on the same PVC"
  kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
  # The gateway opens state.db at start; give it a moment before reading.
  STATE_BEFORE=absent
  for _ in $(seq 1 24); do
    STATE_BEFORE=$(hpy "$STATE_VER_PY")
    [ "$STATE_BEFORE" = "$EXPECT_FROM_STATE_VERSION" ] && break
    sleep 5
  done
  say "state.db schema_version on ${FROM_IMAGE}: ${STATE_BEFORE}"
  [ "$STATE_BEFORE" = "$EXPECT_FROM_STATE_VERSION" ] \
    || { say "state.db is ${STATE_BEFORE} on ${FROM_IMAGE}, not ${EXPECT_FROM_STATE_VERSION}; cannot test the ${EXPECT_FROM_STATE_VERSION} -> ${EXPECT_STATE_VERSION} step"; exit 1; }
  hpy "$SEED_PY"
  KEYS=$(hpy "$KEYS_PY")
  grep -qx "config_version ${SEED_CONFIG_VERSION}" <<<"$KEYS" || { say "the seed did not take"; echo "$KEYS"; exit 1; }
  receipt "seeded a schema-${SEED_CONFIG_VERSION} config.yaml on ${FROM_IMAGE} (rehearsal values)"
  POD_FROM=$(hermes_pod)
  helm upgrade hermes "$HERE" -n "$NS" --reuse-values "${HERMES_IMAGE_ARGS[@]}"
  kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
  POD_UP=$(hermes_pod)
  say "pod: ${POD_FROM} -> ${POD_UP}"
  [ -n "$POD_UP" ] && [ "$POD_UP" != "$POD_FROM" ]
  kubectl -n "$NS" logs "$POD_UP" > /tmp/hermes-upgrade.log
  grep -F '[config-migrate]' /tmp/hermes-upgrade.log || true
  grep -qF "[config-migrate] Migrating config schema ${SEED_CONFIG_VERSION} -> ${EXPECT_CONFIG_VERSION}" /tmp/hermes-upgrade.log \
    || { say "no migration log line for ${SEED_CONFIG_VERSION} -> ${EXPECT_CONFIG_VERSION}"; tail -80 /tmp/hermes-upgrade.log; exit 1; }
  KEYS=$(hpy "$KEYS_PY")
  echo "$KEYS"
  grep -qx "config_version ${EXPECT_CONFIG_VERSION}" <<<"$KEYS" \
    || { say "config.yaml is not at schema ${EXPECT_CONFIG_VERSION}"; exit 1; }
  if grep -qE 'MISSING|DISABLED' <<<"$KEYS"; then
    say "the migration dropped, changed or disabled a seeded key"; exit 1
  fi
  if grep -qE ' on-pvc$' <<<"$KEYS"; then
    say "a managed-pinned key is still on the PVC after the migration's save"; exit 1
  fi
  grep -F 'managed setting(s) were not saved' /tmp/hermes-upgrade.log \
    | grep -F 'model.api_key' | grep -qF 'model.base_url' \
    || { say "no 'not saved' line naming the pinned keys"; exit 1; }
  hpy "$BAK_PY" || { say "the pre-migration backup is missing, not hermes-owned or world-readable"; exit 1; }
  # The PVC's own base_url is shadowed: the managed value still wins.
  hexec deploy/hermes -- hermes config get model.base_url | grep -F "$ENGINE_URL" >/dev/null
  STATE_AFTER=""
  for _ in $(seq 1 24); do
    STATE_AFTER=$(hpy "$STATE_VER_PY")
    [ "$STATE_AFTER" = "$EXPECT_STATE_VERSION" ] && break
    sleep 5
  done
  [ "$STATE_AFTER" = "$EXPECT_STATE_VERSION" ] \
    || { say "state.db schema_version is ${STATE_AFTER}, not ${EXPECT_STATE_VERSION}"; exit 1; }
  receipt "in-place upgrade: config ${SEED_CONFIG_VERSION} -> ${EXPECT_CONFIG_VERSION} (unpinned keys kept, pinned keys left the PVC, backup written, logged), state.db ${STATE_BEFORE} -> ${STATE_AFTER}, managed base_url still wins"
  hpy "$UNSEED_PY"
  KEYS=$(hpy "$KEYS_PY")
  if grep -qE '^mcp_servers.smoke-mcp present$|^model.context_length present$' <<<"$KEYS"; then
    say "the upgrade seed is still on the PVC"; echo "$KEYS"; exit 1
  fi
  say "upgrade seed removed (smoke-mcp, model.context_length); later steps match a plain run"
  assert_hermes_owned "after the upgrade leg"
fi
# The provider config is declared (HERMES_CONFIG, the managed scope), so the
# gateway boots with it — no exec-time seeding. What remains is real agent
# state that must ride the backup: the SOUL.md marker and one UNPINNED key set
# through exec (agent.max_turns), which lands in $HERMES_HOME/config.yaml.
say "seeding the SOUL.md marker + one exec-set, unpinned config key (real agent state)..."
hexec deploy/hermes -- \
  sh -c "printf '%s\n' '${MARKER}' >> /opt/data/SOUL.md"
grep -q "$MARKER" \
  <(hexec deploy/hermes -- cat /opt/data/SOUL.md)
hexec deploy/hermes -- hermes config set agent.max_turns 77
hexec deploy/hermes -- hermes config get agent.max_turns | grep -w 77 >/dev/null
receipt "seeded: the SOUL.md marker + agent.max_turns=77 (exec-set, unpinned)"
kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
receipt "hermes pod ready (startup probe through s6 stage2 passed)"
helm test hermes -n "$NS"
receipt "helm test hook: /health 200 + bearer /v1/models 200 through the Service"
# The engine pointer's own hook: /health through the Service -> the bridge mock.
helm test engine -n "$NS"
receipt "engine pointer hook: /health through the Service -> the bridge mock 200"

# ---------- 3b. the declared config: effective, pinned, not on the PVC ----------
# kubectl exec inherits the container env (HERMES_MANAGED_DIR), so `config get`
# reads the effective, overlaid value. Negative checks use `if`, never a bare
# `!` (set -e does not fire on a negated command). Positive greps read the
# whole stream (no -q), so pipefail never sees an early-exit SIGPIPE.
hexec deploy/hermes -- hermes config get model.base_url | grep -F "$ENGINE_URL" >/dev/null
if out=$(hexec deploy/hermes -- hermes config set model.base_url http://elsewhere:8080/v1 2>&1); then
  say "hermes config set changed a pinned key: ${out}"; exit 1
fi
say "pinned-key refusal: ${out}"
if hexec deploy/hermes -- grep -q 'chudmax-engine:8080' /opt/data/config.yaml; then
  say "the declared base_url was written to the PVC's config.yaml"; exit 1
fi
# `hermes doctor` names the active scope and, when it came from the env var,
# "managed dir set via HERMES_MANAGED_DIR=..." (hermes_cli/doctor_config.py
# L132-145 at v1.0.0). Its exit code reflects unrelated checks: read the text.
DOCTOR=$(hexec deploy/hermes -- sh -c 'timeout 180 hermes doctor 2>&1; true')
grep -F 'Managed scope active' <<<"$DOCTOR" || { say "hermes doctor did not report the managed scope"; echo "$DOCTOR" | tail -40; exit 1; }
grep -qF 'HERMES_MANAGED_DIR=' <<<"$DOCTOR" || { say "hermes doctor did not name HERMES_MANAGED_DIR"; exit 1; }
receipt "declared config live via the managed scope (effective, pinned, not on the PVC, reported by hermes doctor)"

# ---------- 3c. a declarative change rolls the pod (checksum/config) ----------
POD_BEFORE=$(hermes_pod)
helm upgrade hermes "$HERE" -n "$NS" --reuse-values \
  --set config.auxiliary.compression.context_length=65537
kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
POD_AFTER=$(hermes_pod)
say "pod: ${POD_BEFORE} -> ${POD_AFTER}"
[ -n "$POD_AFTER" ] && [ "$POD_AFTER" != "$POD_BEFORE" ]
hexec deploy/hermes -- hermes config get auxiliary.compression.context_length | grep -w 65537 >/dev/null
receipt "values change rolled the pod (checksum/config) and the new value is live"

# ---------- 4. backup the whole agent, copy the zip to the runner ----------
POD=$(hermes_pod)
hexec "$POD" -- hermes backup -o /tmp/agent.zip
kubectl cp "${NS}/${POD}:/tmp/agent.zip" /tmp/agent.zip
say "backup zip: $(wc -c </tmp/agent.zip | tr -d ' ') bytes"  # wc, not GNU stat: runs on macOS too
[ -s /tmp/agent.zip ]
receipt "hermes backup captured the home and reached the runner"

# ---------- 5. pod delete: the PVC survives ----------
kubectl -n "$NS" delete pod "$POD"
kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
POD2=$(hermes_pod); [ "$POD2" != "$POD" ] || say "note: same pod name returned (statefulset-like naming)"
grep -q "$MARKER" <(hexec "$POD2" -- cat /opt/data/SOUL.md)
hexec "$POD2" -- hermes config get agent.max_turns | grep -w 77 >/dev/null
receipt "pod delete survived: marker + exec-set config on the same PVC (new pod ${POD2})"

# ---------- 6. restore onto an EMPTY volume ----------
VOL_BEFORE=$(kubectl -n "$NS" get pvc hermes -o jsonpath='{.spec.volumeName}')
kubectl -n "$NS" get pvc hermes
helm uninstall hermes -n "$NS" --wait --timeout 180s
# The chart's PVC carries helm.sh/resource-policy: keep (chart >= 0.2.0): the
# uninstall must leave it, still bound to the same volume (--wait above held
# until the release's other objects were gone).
VOL_KEPT=$(kubectl -n "$NS" get pvc hermes -o jsonpath='{.spec.volumeName}') \
  || { say "the PVC did not survive the uninstall (resource-policy: keep)"; kubectl -n "$NS" get pvc,pod; exit 1; }
[ "$VOL_KEPT" = "$VOL_BEFORE" ]
receipt "uninstall kept the PVC (resource-policy: keep) on the same volume (${VOL_KEPT})"
# Dropping the data is a deliberate, manual delete. CI receipt (run #11): a
# delete returns while the PVC is still Terminating — --for=delete is the
# canonical wait (NotFound reads as already-deleted).
kubectl -n "$NS" delete pvc hermes --wait=false
kubectl -n "$NS" wait --for=delete pvc/hermes --timeout=180s \
  || { say "the PVC did not delete — not the empty-volume case"; kubectl -n "$NS" get pvc,pod; exit 1; }
receipt "the manual PVC delete dropped the data (the empty-volume case)"
helm install hermes "$HERE" -n "$NS" "${HERMES_IMAGE_ARGS[@]}" \
  --set fullnameOverride=hermes --set apiServer.key="$KEY" "${HERMES_CONFIG[@]}"
kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
VOL_AFTER=$(kubectl -n "$NS" get pvc hermes -o jsonpath='{.spec.volumeName}')
say "volume: ${VOL_BEFORE} -> ${VOL_AFTER}"
[ -n "$VOL_BEFORE" ] && [ -n "$VOL_AFTER" ] && [ "$VOL_BEFORE" != "$VOL_AFTER" ]
receipt "fresh PVC, fresh volume (${VOL_AFTER}) — empty by construction"
# The declared config needs no import: the chart re-applies it to the new pod.
hexec deploy/hermes -- hermes config get model.base_url | grep -F "$ENGINE_URL" >/dev/null
receipt "declared config survives a fresh PVC with no import (the chart re-applies it)"
kubectl cp /tmp/agent.zip "${NS}/$(hermes_pod):/tmp/agent.zip"
# Inside the s6 image the running gateway holds state.db open, and stage2 has
# already seeded config.yaml/.env on the fresh volume: stop the s6 gateway so
# state.db has no live holder, pass --force for non-interactive overwrite, and
# mark desired_state back up (`hermes gateway start`) before the rollout restart.
hexec deploy/hermes -- hermes gateway stop
hexec deploy/hermes -- hermes import /tmp/agent.zip --force
hexec deploy/hermes -- hermes gateway start
kubectl -n "$NS" rollout restart deploy/hermes
kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
grep -q "$MARKER" <(hexec deploy/hermes -- cat /opt/data/SOUL.md)
hexec deploy/hermes -- hermes config get agent.max_turns | grep -w 77 >/dev/null
hexec deploy/hermes -- hermes config get model.base_url | grep -F "$ENGINE_URL" >/dev/null
receipt "restore onto the empty volume: marker + exec-set config back (hermes import), declared config intact"

# ---------- 7. chat through the Service -> the mock engine's scripted turn ----------
say "chat completion through the hermes Service (port-forward)..."
# IPv4 only: the curls below use 127.0.0.1, and without --address kubectl
# keeps going on [::1] alone when 127.0.0.1:18642 is taken.
kubectl -n "$NS" port-forward --address 127.0.0.1 svc/hermes 18642:8642 >/tmp/pf.log 2>&1 &
PF=$!
trap 'kill $PF 2>/dev/null || true; docker rm -f hermes-mock-engine >/dev/null 2>&1 || true' EXIT
for _ in $(seq 1 20); do grep -q 'Forwarding from 127.0.0.1:18642' /tmp/pf.log && break; sleep 1; done
grep -q 'Forwarding from 127.0.0.1:18642' /tmp/pf.log || { say "port-forward did not bind 127.0.0.1:18642"; cat /tmp/pf.log; exit 1; }
CHAT_OK=""
for _ in $(seq 1 5); do
  CHAT_OK=$(curl -sS -m 120 -X POST \
    -H "Authorization: Bearer ${KEY}" -H 'Content-Type: application/json' \
    -d '{"model":"hermes-agent","messages":[{"role":"user","content":"Say hi"}]}' \
    http://127.0.0.1:18642/v1/chat/completions | python3 -c "
import json,sys
try:
    r=json.load(sys.stdin)
    print(r['choices'][0]['message']['content'])
except Exception as e:
    print(f'ERR {e}')") || CHAT_OK=""
  echo "$CHAT_OK" | grep -q "Hello from the mock engine" && break
  sleep 5
done
echo "$CHAT_OK" | grep -q "Hello from the mock engine" \
  || { say "chat failed; hermes logs:"; kubectl -n "$NS" logs deploy/hermes --tail=80 || true; exit 1; }
receipt "chat through the Service -> the mock engine's scripted turn"

# The API contract (gateway/platforms/api_server.py L2268-2318 at v1.0.0):
# /health is public; /health/detailed and /v1/models need the bearer key and
# answer 401 without it. The helm test hook covers the bearer 200.
for route in /health:200 /health/detailed:401 /v1/models:401; do
  path="${route%%:*}" want="${route##*:}"
  got=$(curl -sS -o /dev/null -m 10 -w '%{http_code}' "http://127.0.0.1:18642${path}")
  say "GET ${path} without a bearer -> ${got} (want ${want})"
  [ "$got" = "$want" ]
done
receipt "API contract: /health 200 public; /health/detailed and /v1/models 401 without the bearer"

# ---------- 8. the mcp chart's ingress policy admits hermes (same namespace) ----------
MCP_POD_IP=$(kubectl -n "$NS" get pod -l app.kubernetes.io/name=chudmax-mcp \
  -o jsonpath='{.items[0].status.podIP}')
say "mcp pod IP: ${MCP_POD_IP} (the Service is endpoint-less pre-artifact — the phase-6 lesson)"
CODE=$(hexec deploy/hermes -- curl -s -o /dev/null -m 10 -w '%{http_code}' \
  -X POST -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
  "http://${MCP_POD_IP}:8080/mcp")
say "hermes -> mcp pod POST /mcp (initialize) -> ${CODE}"
[ "$CODE" = "200" ]
receipt "mcp ingress NetworkPolicy admits hermes (same-namespace rule, 200)"

# ---------- 8b. the Webapp switch: off, loopback, exposed, off again ----------
# Same release, helm upgrade --reuse-values, one cluster. The gateway serves
# the Webapp on its own listener when the managed config says
# webapp.enabled (gateway/webapp_listener.py at v1.0.0). Upstream surfaces
# these legs rely on (v1.0.0):
#   - GET /api/sessions?limit=1: a token-gated API route
#     (hermes_cli/web_routers/sessions.py L290; upstream's own authenticated
#     self-test route, hermes_cli/web_server.py L615);
#   - loopback: the X-Hermes-Session-Token header (web_server.py L234, L306-317),
#     a missing token -> 401 {"detail":"Unauthorized"} (L471-490), a foreign
#     Host -> 400 (L395-411); the token file is webapp/session-token under
#     HERMES_HOME, 43 url-safe chars (gateway/webapp_listener.py L35-36, L283-308);
#   - exposed (sign-in gate): /api/* with no session -> 401 with
#     "error":"unauthenticated", an HTML route -> 302 to /login
#     (hermes_cli/dashboard_auth/middleware.py L112-127); POST
#     /auth/password-login {"provider":"basic",username,password} -> 200
#     {"ok":true} plus session cookies, bad credentials -> 401
#     (hermes_cli/dashboard_auth/routes.py L560-610; provider name "basic",
#     plugins/dashboard_auth/basic/__init__.py L154); 10 attempts/min/IP.
# Secrets: the session token and the rehearsal password are generated or read
# into files under a mode-700 temp dir and sent from there; never printed.
say "Webapp legs: off -> loopback -> exposed -> off, on the same release"
WEBAPP_PORT=9120
WEBAPP_HEX=23A0                          # 9120 in /proc/net/tcp's hex
PROBE=webapp-probe                       # a second pod in the namespace
WA_SECRET=hermes-webapp-smoke-auth       # the rehearsal sign-in Secret (generated values, removed in W4)
WA_TMP=$(mktemp -d)
chmod 700 "$WA_TMP"
WPF=""
trap 'kill $PF $WPF 2>/dev/null || true; rm -rf "$WA_TMP"; docker rm -f hermes-mock-engine >/dev/null 2>&1 || true' EXIT

# LISTEN sockets on the Webapp port, from the pod's own /proc/net/tcp{,6} (no
# ss/netstat needed in the image): local_address in hex, 0100007F:23A0 =
# 127.0.0.1, 00000000:23A0 = 0.0.0.0. Prints nothing when there is none.
webapp_listeners() {
  hexec deploy/hermes -- sh -c 'cat /proc/net/tcp; cat /proc/net/tcp6 2>/dev/null || true' \
    | awk -v p=":${WEBAPP_HEX}" '$4 == "0A" && substr($2, length($2) - 4) == p {print $2}' | sort -u
}
# Poll until the listeners match a mode: off (none), loopback (127.0.0.1 and
# nothing but loopback), all (0.0.0.0). The listener starts after the
# gateway, so a fresh pod can be Ready a few seconds before it binds.
wait_webapp() {
  local mode="$1" l="" _
  for _ in $(seq 1 40); do
    l=$(webapp_listeners)
    case "$mode" in
      off) [ -z "$l" ] && break ;;
      loopback)
        if grep -qx "0100007F:${WEBAPP_HEX}" <<<"$l" \
            && ! grep -vqxE "0100007F:${WEBAPP_HEX}|0{24}01000000:${WEBAPP_HEX}" <<<"$l"; then
          break
        fi ;;
      all) grep -qx "00000000:${WEBAPP_HEX}" <<<"$l" && break ;;
    esac
    l="TIMEOUT ${l}"
    sleep 3
  done
  case "$l" in
    TIMEOUT*)
      say "Webapp listeners on ${WEBAPP_PORT}: '${l#TIMEOUT }' (want ${mode})"
      kubectl -n "$NS" logs deploy/hermes --tail=200 | grep -i 'webapp' | tail -20 || true
      return 1 ;;
  esac
  say "Webapp listeners on ${WEBAPP_PORT}: '$(tr '\n' ' ' <<<"$l")' (${mode})"
}
webapp_upgrade() {
  local before after
  before=$(hermes_pod)
  helm upgrade hermes "$HERE" -n "$NS" --reuse-values "$@"
  kubectl -n "$NS" rollout status deploy/hermes --timeout=360s
  after=$(hermes_pod)
  say "pod: ${before} -> ${after}"
  [ -n "$after" ] && [ "$after" != "$before" ]
}
managed_cm() { kubectl -n "$NS" get configmap hermes-config -o jsonpath='{.data.config\.yaml}'; }
svc_ports() { kubectl -n "$NS" get svc hermes -o jsonpath='{.spec.ports[*].name}'; }
env_names() { kubectl -n "$NS" get deploy hermes -o jsonpath='{.spec.template.spec.containers[0].env[*].name}'; }
pexec() { kubectl -n "$NS" exec "$PROBE" -- "$@"; }
# The API server on 8642 is a separate listener: the same answers in every mode.
api_unchanged() {
  local got
  got=$(pexec curl -sS -o /dev/null -m 10 -w '%{http_code}' "http://hermes:8642/health" || true)
  [ "$got" = "200" ] || { say "8642 /health -> ${got} (want 200) with the Webapp ${1}"; return 1; }
  got=$(pexec curl -sS -o /dev/null -m 10 -w '%{http_code}' "http://hermes:8642/v1/models" || true)
  [ "$got" = "401" ] || { say "8642 /v1/models without a bearer -> ${got} (want 401) with the Webapp ${1}"; return 1; }
  receipt "API 8642 unchanged with the Webapp ${1}: /health 200, /v1/models 401 without the bearer"
}

kubectl -n "$NS" delete pod "$PROBE" --ignore-not-found --wait=true
kubectl -n "$NS" run "$PROBE" --image=curlimages/curl:8.12.1 --restart=Never \
  --command -- sleep 3600
kubectl -n "$NS" wait --for=condition=Ready "pod/${PROBE}" --timeout=180s

# W1: the default renders nothing Webapp: no listener, no managed keys.
wait_webapp off
CM=$(managed_cm)
if grep -qE '^(webapp|telemetry):' <<<"$CM"; then
  say "the default release's managed config carries webapp/telemetry keys:"; echo "$CM"; exit 1
fi
if grep -qw webapp <<<"$(svc_ports)"; then say "the default Service has a webapp port"; exit 1; fi
receipt "W1 Webapp off (default): no ${WEBAPP_PORT} listener in the pod, no webapp key in the managed config, no Service port"
api_unchanged "off"

# W2: enabled, loopback.
webapp_upgrade --set webapp.enabled=true
CM=$(managed_cm)
if ! grep -qx '  host: 127.0.0.1' <<<"$CM" || ! grep -qx "  port: ${WEBAPP_PORT}" <<<"$CM"; then
  say "the managed config does not pin the loopback Webapp:"; echo "$CM"; exit 1
fi
grep -A1 '^  shared_metrics:' <<<"$CM" | grep -qx '    enabled: false' \
  || { say "the managed config does not pin telemetry.shared_metrics.enabled false"; echo "$CM"; exit 1; }
if grep -q 'public_url' <<<"$CM"; then say "the chart set webapp.public_url"; exit 1; fi
if grep -qw webapp <<<"$(svc_ports)"; then say "the loopback Webapp got a Service port"; exit 1; fi
wait_webapp loopback
kubectl -n "$NS" port-forward --address 127.0.0.1 deploy/hermes "1${WEBAPP_PORT}:${WEBAPP_PORT}" \
  >/tmp/pf-webapp.log 2>&1 &
WPF=$!
for _ in $(seq 1 20); do grep -q "Forwarding from 127.0.0.1:1${WEBAPP_PORT}" /tmp/pf-webapp.log && break; sleep 1; done
grep -q "Forwarding from 127.0.0.1:1${WEBAPP_PORT}" /tmp/pf-webapp.log \
  || { say "port-forward did not bind 127.0.0.1:1${WEBAPP_PORT}"; cat /tmp/pf-webapp.log; exit 1; }
# The session token: read via exec (root reads the hermes-owned 0600 file),
# shape-checked by length, written as a curl header file; never echoed.
WTOKEN=$(hexec deploy/hermes -- cat /opt/data/webapp/session-token | tr -d '[:space:]')
[ "${#WTOKEN}" = "43" ] || { say "the session token is not upstream's 43-char shape (length ${#WTOKEN})"; exit 1; }
printf 'X-Hermes-Session-Token: %s\n' "$WTOKEN" > "${WA_TMP}/token.hdr"
unset WTOKEN
WURL="http://127.0.0.1:1${WEBAPP_PORT}/api/sessions?limit=1"
wcode() { curl -sS -o /dev/null -m 10 -w '%{http_code}' "$@" || true; }
got=$(wcode -H @"${WA_TMP}/token.hdr" "$WURL")
say "loopback: GET /api/sessions with the session token -> ${got} (want 200)"
[ "$got" = "200" ]
got=$(wcode "$WURL")
say "loopback: GET /api/sessions without the token -> ${got} (want 401)"
[ "$got" = "401" ]
got=$(wcode -H @"${WA_TMP}/token.hdr" -H 'Host: webapp-smoke.example' "$WURL")
say "loopback: GET /api/sessions with a foreign Host header -> ${got} (want 400)"
[ "$got" = "400" ]
kill "$WPF" 2>/dev/null || true
WPF=""
rm -f "${WA_TMP}/token.hdr"
HERMES_POD_IP=$(kubectl -n "$NS" get pod "$(hermes_pod)" -o jsonpath='{.status.podIP}')
rc=0
pexec curl -sS -o /dev/null -m 5 "http://${HERMES_POD_IP}:${WEBAPP_PORT}/api/health" || rc=$?
say "loopback: a second pod -> ${HERMES_POD_IP}:${WEBAPP_PORT} -> exit ${rc} (want non-zero)"
[ "$rc" != "0" ]
receipt "W2 Webapp loopback: 127.0.0.1:${WEBAPP_PORT} only; token-authenticated API 200 through port-forward, 401 without it, 400 for a foreign Host; unreachable from another pod"
api_unchanged "on loopback"

# W3: enabled, exposed, upstream's username/password sign-in from a Secret.
# Rehearsal values, generated here, written to a 0600 env file (not argv).
WA_USER=kind-smoke-admin
WA_PASS=$(openssl rand -hex 16)
{
  printf 'HERMES_DASHBOARD_BASIC_AUTH_USERNAME=%s\n' "$WA_USER"
  printf 'HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=%s\n' "$WA_PASS"
  printf 'HERMES_DASHBOARD_BASIC_AUTH_SECRET=%s\n' "$(openssl rand -base64 32)"
} > "${WA_TMP}/auth.env"
kubectl -n "$NS" delete secret "$WA_SECRET" --ignore-not-found
kubectl -n "$NS" create secret generic "$WA_SECRET" --from-env-file="${WA_TMP}/auth.env"
rm -f "${WA_TMP}/auth.env"
webapp_upgrade --set webapp.expose=true --set webapp.auth.existingSecret="$WA_SECRET"
grep -qx '  host: 0.0.0.0' <<<"$(managed_cm)" || { say "the managed config does not pin host 0.0.0.0"; exit 1; }
grep -qw webapp <<<"$(svc_ports)" || { say "the Service has no webapp port: $(svc_ports)"; exit 1; }
WSVC_PORT=$(kubectl -n "$NS" get svc hermes -o jsonpath='{.spec.ports[?(@.name=="webapp")].port}')
[ "$WSVC_PORT" = "$WEBAPP_PORT" ]
grep -qw HERMES_DASHBOARD_BASIC_AUTH_USERNAME <<<"$(env_names)"
wait_webapp all
WBASE="http://hermes:${WEBAPP_PORT}"
out=$(pexec curl -sS -m 10 -w '\n%{http_code}' "${WBASE}/api/sessions?limit=1" || true)
say "exposed: GET /api/sessions with no session -> $(tail -n1 <<<"$out") (want 401, unauthenticated)"
# Two plain commands, not an && list: set -e ignores a failure in any but the
# last command of a list, so a 200 here (the gate open) would slip through.
[ "$(tail -n1 <<<"$out")" = "401" ]
grep -q '"unauthenticated"' <<<"$out"
out=$(pexec curl -sS -o /dev/null -m 10 -w '%{http_code} %{redirect_url}' "${WBASE}/" || true)
say "exposed: GET / with no session -> ${out} (want 302 to /login)"
case "$out" in "302 "*/login*) ;; *) exit 1 ;; esac
login_body() {
  WA_U="$WA_USER" WA_P="$1" python3 -c 'import json,os
print(json.dumps({"provider": "basic", "username": os.environ["WA_U"], "password": os.environ["WA_P"]}))'
}
login() {  # stdin: the JSON body; prints "<code> <body>"
  kubectl -n "$NS" exec -i "$PROBE" -- curl -sS -m 10 -c /tmp/wa.jar \
    -H 'Content-Type: application/json' --data-binary @- \
    -w '\n%{http_code}' "${WBASE}/auth/password-login" || true
}
out=$(login_body "wrong-$(openssl rand -hex 4)" | login)
say "exposed: POST /auth/password-login with a wrong password -> $(tail -n1 <<<"$out") (want 401)"
[ "$(tail -n1 <<<"$out")" = "401" ]
out=$(login_body "$WA_PASS" | login)
say "exposed: POST /auth/password-login with the Secret's credentials -> $(tail -n1 <<<"$out") (want 200)"
[ "$(tail -n1 <<<"$out")" = "200" ]
grep -qE '"ok": ?true' <<<"$out"
unset WA_PASS
got=$(pexec curl -sS -o /dev/null -m 10 -b /tmp/wa.jar -w '%{http_code}' "${WBASE}/api/sessions?limit=1" || true)
say "exposed: GET /api/sessions with the sign-in cookies -> ${got} (want 200)"
[ "$got" = "200" ]
receipt "W3 Webapp exposed: 0.0.0.0:${WEBAPP_PORT}, Service port webapp; through the Service sign-in is required (API 401, page 302 /login), a wrong password 401, the Secret's password signs in and the API answers 200"
api_unchanged "exposed"

# W4: back off; the release returns to the default Webapp values.
webapp_upgrade --set webapp.enabled=false --set webapp.expose=false --set webapp.auth.existingSecret=
wait_webapp off
if grep -qE '^(webapp|telemetry):' <<<"$(managed_cm)"; then say "the managed config still carries webapp/telemetry"; exit 1; fi
if grep -qw webapp <<<"$(svc_ports)"; then say "the Service still has a webapp port"; exit 1; fi
if grep -q HERMES_DASHBOARD_BASIC_AUTH <<<"$(env_names)"; then say "the pod still has the sign-in env"; exit 1; fi
api_unchanged "off again"
kubectl -n "$NS" delete pod "$PROBE" --wait=false
kubectl -n "$NS" delete secret "$WA_SECRET"
receipt "W4 Webapp off again: listener gone, managed config, Service and env back to the default; probe pod and rehearsal Secret removed"

# ---------- 9. ownership: nothing under /opt/data escaped the hermes user ----------
assert_hermes_owned "after backup, restore, the chat and the Webapp legs"

echo
UPGRADE_NOTE=""
[ -z "$FROM_IMAGE" ] || UPGRADE_NOTE=", in-place upgrade from ${FROM_IMAGE}"
echo "RECEIPT: all phase-9 checks passed on ${HERMES_IMAGE} (install+hook, declared config, pod-delete, PVC kept on uninstall, restore-onto-empty-volume, mock-engine chat, API auth, mcp admission, Webapp off/loopback/exposed/off, ownership${UPGRADE_NOTE})"
