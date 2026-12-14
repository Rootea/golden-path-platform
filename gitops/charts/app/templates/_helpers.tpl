{{- define "app.name" -}}
{{- required "metadata.name is required" .Values.metadata.name -}}
{{- end }}

{{- define "app.selectorLabels" -}}
app.kubernetes.io/name: {{ include "app.name" . }}
{{- end }}

{{- define "app.labels" -}}
{{ include "app.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
platform.example.com/team: {{ .Values.metadata.team }}
platform.example.com/environment: {{ .Values.environment }}
{{- end }}

{{/* Effective settings for the current environment: spec.environments.<env> over spec, over platform defaults. */}}
{{- define "app.config" -}}
{{- $envs := .Values.spec.environments -}}
{{- if not (hasKey $envs .Values.environment) -}}
{{- fail (printf "environment %q is not listed in spec.environments" .Values.environment) -}}
{{- end -}}
{{- $e := index $envs .Values.environment | default dict -}}
{{- $size := $e.size | default .Values.spec.size -}}
{{- $t := index .Values.platform.types .Values.spec.type -}}
{{- $env := mergeOverwrite (dict) ($t.env | default dict) (.Values.spec.env | default dict) ($e.env | default dict) (dict "APP_ENV" .Values.environment) -}}
{{- toYaml (dict
  "replicas" ($e.replicas | default 1)
  "autoscaling" ($e.autoscaling | default dict)
  "resources" ($e.resources | default (index .Values.platform.sizes $size))
  "rollout" (mergeOverwrite (deepCopy .Values.platform.rollout) ($t.rollout | default dict) ($e.rollout | default dict))
  "type" $t
  "env" $env) -}}
{{- end }}

{{- define "app.minReplicas" -}}
{{- $c := include "app.config" . | fromYaml -}}
{{- if $c.autoscaling -}}{{ $c.autoscaling.minReplicas }}{{- else -}}{{ $c.replicas }}{{- end -}}
{{- end }}

{{- define "app.host" -}}
{{ .Values.spec.expose.host }}.{{ .Values.environment }}.{{ .Values.platform.domain }}
{{- end }}
