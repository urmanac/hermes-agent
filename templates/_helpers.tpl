{{/* Common helpers for the hermes-agent chart. */}}

{{- define "hermes-agent.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "hermes-agent.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "hermes-agent.labels" -}}
app.kubernetes.io/name: {{ include "hermes-agent.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "hermes-agent.selectorLabels" -}}
app.kubernetes.io/name: {{ include "hermes-agent.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "hermes-agent.image" -}}
{{- $i := .Values.image -}}
{{- if $i.digest -}}
{{- printf "%s@%s" $i.repository $i.digest -}}
{{- else -}}
{{- printf "%s:%s" $i.repository $i.tag -}}
{{- end -}}
{{- end -}}

{{/* The Secret that carries API_SERVER_KEY: an existing one by name, or the
chart-created release Secret. Only meaningful when apiServer.enabled. */}}
{{- define "hermes-agent.apiKeySecretName" -}}
{{- .Values.apiServer.existingSecret | default (include "hermes-agent.fullname" .) -}}
{{- end -}}

{{/* The managed-scope directory: a ConfigMap mount selected by HERMES_MANAGED_DIR.
Not /etc/hermes: the image keeps chromium-executable-path and
image-provenance.json there, and a directory mount would shadow them. */}}
{{- define "hermes-agent.managedDir" -}}/etc/hermes-managed{{- end -}}

{{/* Refuse literal credentials in .Values.config. A leaf whose WHOLE key name
(case-insensitive) is one of these names, alone or with a "<prefix>_" in
front (openai_api_key, bot_token, client_secret): api_key/apikey,
access_key/accesskey, secret_key/secretkey, private_key/privatekey, token,
secret, password, password_hash, credential(s); or authorization (an HTTP
header). password_hash covers the Webapp sign-in's dashboard.basic_auth
block, whose password and secret the older names already catch. Such a
leaf must be an env reference "${VAR}" (expanded by Hermes against the
container environment, fed from a Secret via extraEnv), the empty string,
"none", or null; an authorization leaf may also be "Bearer ${VAR}". Keys that
merely contain such a word (max_tokens, tokenizer) are not checked, and
neither are credential-shaped values under other key names: this guards these
key names, it does not detect secrets. Recursive over maps and lists. The
failure names the key path, never the value. */}}
{{- define "hermes-agent.assertNoLiteralSecrets" -}}
{{- $path := .path -}}
{{- if kindIs "map" .v -}}
{{- range $k, $v := .v -}}
{{- $p := printf "%s.%s" $path $k -}}
{{- if or (kindIs "map" $v) (kindIs "slice" $v) -}}
{{- include "hermes-agent.assertNoLiteralSecrets" (dict "v" $v "path" $p) -}}
{{- else if and (regexMatch "(?i)^authorization$" (toString $k)) (not (kindIs "invalid" $v)) (not (regexMatch "^(|none|(Bearer )?\\$\\{[A-Za-z_][A-Za-z0-9_]*\\})$" (toString $v))) -}}
{{- fail (printf "hermes-agent: %s must not carry a literal credential; write \"Bearer ${ENV_VAR}\" and feed ENV_VAR from a Secret via extraEnv" $p) -}}
{{- else if and (regexMatch "(?i)^(.*_)?(api_?key|access_?key|secret_?key|private_?key|token|secret|password|password_?hash|credentials?)$" (toString $k)) (not (kindIs "invalid" $v)) (not (regexMatch "^(|none|\\$\\{[A-Za-z_][A-Za-z0-9_]*\\})$" (toString $v))) -}}
{{- fail (printf "hermes-agent: %s must not carry a literal credential; write \"${ENV_VAR}\" and feed ENV_VAR from a Secret via extraEnv" $p) -}}
{{- end -}}
{{- end -}}
{{- else if kindIs "slice" .v -}}
{{- range $i, $item := .v -}}
{{- include "hermes-agent.assertNoLiteralSecrets" (dict "v" $item "path" (printf "%s[%d]" $path $i)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* The webapp block, read defensively and normalized, as JSON: use it as
`include "hermes-agent.webapp" . | fromJson`. A release first installed from
chart 0.1.0 and upgraded with `helm upgrade --reuse-values` renders against
0.1.0's values, which have no webapp block at all; every template reads the
Webapp through this helper so a missing block (or auth block) means off, with
the defaults below, never a nil-pointer render failure. */}}
{{- define "hermes-agent.webapp" -}}
{{- $w := .Values.webapp | default dict -}}
{{- $a := get $w "auth" | default dict -}}
{{- $o := get $a "oidc" | default dict -}}
{{- $t := get $w "trustedProxies" | default dict -}}
{{- $basic := get $a "existingSecret" | default "" -}}
{{- $oidc := get $o "existingSecret" | default "" -}}
{{- dict "enabled" (get $w "enabled" | default false) "expose" (get $w "expose" | default false) "port" (ternary (get $w "port") 9120 (hasKey $w "port")) "existingSecret" $basic "oidcSecret" $oidc "signIn" (or $basic $oidc | default "") "publicUrl" (get $w "publicUrl" | default "" | toString) "tpSecret" (get $t "existingSecret" | default "") "tpKeys" (get $t "existingSecretKeys" | default (list "HERMES_WEBAPP_TRUSTED_PROXY")) | toJson -}}
{{- end -}}

{{/* Whether the managed scope renders (the ConfigMap, HERMES_MANAGED_DIR, the
mount, checksum/config): a declared config, or the Webapp switch, which pins
its own keys there. Empty string = no. */}}
{{- define "hermes-agent.managed" -}}
{{- $wa := include "hermes-agent.webapp" . | fromJson -}}
{{- if or .Values.config $wa.enabled -}}true{{- end -}}
{{- end -}}

{{/* The managed config.yaml: .Values.config as declared, plus, when
webapp.enabled, the chart-owned Webapp keys (enabled, host, port; the
assertWebapp guard refuses them under .Values.config.webapp; public_url is
never set here) and telemetry.shared_metrics.enabled: false unless
.Values.config declares a telemetry block itself. With webapp.enabled false
this is toYaml .Values.config unchanged. */}}
{{- define "hermes-agent.managedConfig" -}}
{{- $wa := include "hermes-agent.webapp" . | fromJson -}}
{{- $cfg := deepCopy (.Values.config | default dict) -}}
{{- if $wa.enabled -}}
{{- $w := dict -}}
{{- if kindIs "map" (get $cfg "webapp") -}}
{{- $w = get $cfg "webapp" -}}
{{- end -}}
{{- $_ := set $w "enabled" true -}}
{{- $_ := set $w "host" (ternary "0.0.0.0" "127.0.0.1" (and $wa.expose true)) -}}
{{- $_ := set $w "port" (int $wa.port) -}}
{{- if $wa.publicUrl -}}
{{- $_ := set $w "public_url" $wa.publicUrl -}}
{{- end -}}
{{- $_ := set $cfg "webapp" $w -}}
{{- if $wa.tpSecret -}}
{{- $d := dict -}}
{{- if kindIs "map" (get $cfg "dashboard") -}}
{{- $d = get $cfg "dashboard" -}}
{{- end -}}
{{- $refs := list -}}
{{- range $k := $wa.tpKeys -}}
{{- $refs = append $refs (printf "${%s}" $k) -}}
{{- end -}}
{{- $_ := set $d "trusted_proxies" $refs -}}
{{- $_ := set $cfg "dashboard" $d -}}
{{- end -}}
{{- if not (hasKey $cfg "telemetry") -}}
{{- $_ := set $cfg "telemetry" (dict "shared_metrics" (dict "enabled" false)) -}}
{{- end -}}
{{- end -}}
{{- toYaml $cfg -}}
{{- end -}}

{{/* Webapp render guards. The chart owns webapp.enabled/host/port: under
config.webapp they would bypass the switch (a 0.0.0.0 listener with no
sign-in guard and no port) and are refused whether or not the switch is on.
config.webapp.public_url is refused with the switch off (it does nothing
there). With the switch on: expose (0.0.0.0) forces sign-in upstream with no
off switch and the Webapp refuses to start without a provider, so expose needs
the Secret; a public_url whose host is not loopback (localhost, 127.0.0.1,
[::1]) turns the same sign-in gate on even on a loopback bind, and with no
provider the whole gateway exits 78, so it needs the Secret too, in either
mode; and webapp.port must differ from apiServer.port (one pod, one port
space). */}}
{{- define "hermes-agent.assertWebapp" -}}
{{- $w := include "hermes-agent.webapp" . | fromJson -}}
{{- $cw := get (.Values.config | default dict) "webapp" -}}
{{- $pub := "" -}}
{{- if kindIs "map" $cw -}}
{{- range $k := list "enabled" "host" "port" -}}
{{- if hasKey $cw $k -}}
{{- fail (printf "hermes-agent: config.webapp.%s is chart-owned; use webapp.enabled, webapp.expose (host) and webapp.port instead" $k) -}}
{{- end -}}
{{- end -}}
{{- $pub = get $cw "public_url" | default "" | toString -}}
{{- end -}}
{{- if and $pub (not $w.enabled) -}}
{{- fail "hermes-agent: config.webapp.public_url is set but webapp.enabled is false; turn the Webapp on with webapp.enabled or drop public_url" -}}
{{- end -}}
{{- $cd := get (.Values.config | default dict) "dashboard" -}}
{{- if and (not $w.enabled) (or $w.publicUrl $w.oidcSecret $w.tpSecret) -}}
{{- fail "hermes-agent: webapp.publicUrl, webapp.auth.oidc.existingSecret and webapp.trustedProxies.existingSecret need webapp.enabled; turn the Webapp on or drop them" -}}
{{- end -}}
{{- if $w.enabled -}}
{{- if and $w.existingSecret $w.oidcSecret -}}
{{- fail "hermes-agent: set one sign-in provider: webapp.auth.existingSecret (username/password) or webapp.auth.oidc.existingSecret (self-hosted OIDC), not both" -}}
{{- end -}}
{{- if and $w.publicUrl $pub -}}
{{- fail "hermes-agent: webapp.publicUrl and config.webapp.public_url are both set; use webapp.publicUrl" -}}
{{- end -}}
{{- if and $w.publicUrl (not (regexMatch "^https?://[^/@[:space:]]+(/[^[:space:]]*)?$" $w.publicUrl)) -}}
{{- fail "hermes-agent: webapp.publicUrl must be an http:// or https:// address with no credentials" -}}
{{- end -}}
{{- if and $w.publicUrl (not (regexMatch "(?i)^https?://(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?(/.*)?$" $w.publicUrl)) (not $w.signIn) -}}
{{- fail "hermes-agent: webapp.publicUrl has a non-loopback host and there is no sign-in Secret (webapp.auth.existingSecret or webapp.auth.oidc.existingSecret); upstream turns sign-in on for it and exits the whole gateway (status 78) without a sign-in provider" -}}
{{- end -}}
{{- if $w.tpSecret -}}
{{- if and (kindIs "map" $cd) (hasKey $cd "trusted_proxies") -}}
{{- fail "hermes-agent: config.dashboard.trusted_proxies is chart-owned while webapp.trustedProxies.existingSecret is set; list the addresses in that Secret" -}}
{{- end -}}
{{- if not $w.tpKeys -}}
{{- fail "hermes-agent: webapp.trustedProxies.existingSecretKeys must name at least one key" -}}
{{- end -}}
{{- range $k := $w.tpKeys -}}
{{- if not (regexMatch "^[A-Za-z_][A-Za-z0-9_]*$" (toString $k)) -}}
{{- fail (printf "hermes-agent: webapp.trustedProxies.existingSecretKeys entry %q is not an env var name" (toString $k)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not (or (kindIs "float64" $w.port) (kindIs "int64" $w.port) (kindIs "int" $w.port)) -}}
{{- fail "hermes-agent: webapp.port must be a port number (1-65535)" -}}
{{- else if or (lt (int $w.port) 1) (gt (int $w.port) 65535) -}}
{{- fail "hermes-agent: webapp.port must be a port number (1-65535)" -}}
{{- end -}}
{{- if and .Values.apiServer.enabled (eq (int $w.port) (int .Values.apiServer.port)) -}}
{{- fail "hermes-agent: webapp.port must differ from apiServer.port" -}}
{{- end -}}
{{- if and $w.expose (not $w.signIn) -}}
{{- fail "hermes-agent: webapp.expose requires webapp.auth.existingSecret (username/password: HERMES_DASHBOARD_BASIC_AUTH_USERNAME and _PASSWORD or _PASSWORD_HASH, plus _SECRET) or webapp.auth.oidc.existingSecret (self-hosted OIDC: HERMES_DASHBOARD_OIDC_ISSUER and _CLIENT_ID); upstream forces sign-in on a non-loopback bind and refuses to serve the Webapp without a provider" -}}
{{- end -}}
{{- if and $pub (not (regexMatch "(?i)^https?://(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?(/.*)?$" $pub)) (not $w.signIn) -}}
{{- fail "hermes-agent: config.webapp.public_url has a non-loopback host and there is no webapp.auth.existingSecret or webapp.auth.oidc.existingSecret; upstream turns sign-in on for it and exits the whole gateway (status 78) without a sign-in provider. Set a sign-in Secret or drop public_url" -}}
{{- end -}}
{{- end -}}
{{- end -}}
