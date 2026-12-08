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
secret, password, credential(s); or authorization (an HTTP header). Such a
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
{{- else if and (regexMatch "(?i)^(.*_)?(api_?key|access_?key|secret_?key|private_?key|token|secret|password|credentials?)$" (toString $k)) (not (kindIs "invalid" $v)) (not (regexMatch "^(|none|\\$\\{[A-Za-z_][A-Za-z0-9_]*\\})$" (toString $v))) -}}
{{- fail (printf "hermes-agent: %s must not carry a literal credential; write \"${ENV_VAR}\" and feed ENV_VAR from a Secret via extraEnv" $p) -}}
{{- end -}}
{{- end -}}
{{- else if kindIs "slice" .v -}}
{{- range $i, $item := .v -}}
{{- include "hermes-agent.assertNoLiteralSecrets" (dict "v" $item "path" (printf "%s[%d]" $path $i)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
