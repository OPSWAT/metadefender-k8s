{{/*
Expand the name of the chart.
*/}}
{{- define "mdssc.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "mdssc.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "mdssc.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "mdssc.labels" -}}
helm.sh/chart: {{ include "mdssc.chart" . }}
{{ include "mdssc.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "mdssc.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mdssc.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "mdssc.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "mdssc.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
nginx locations that accept large uploads; every other /api route keeps the nginx 1 MB default.
*/}}
{{- define "mdssc.nginxUploadLocations" -}}
{{- $fileUpload := printf "%sM" (index .Values "mdssc-common-environment" "DIRECT_FILE_UPLOAD_SIZE_MB") -}}
{{- $crossDomain := .Values.mdssc_nginx.cross_domain_stream_max_body_size -}}
{{- $locations := list (dict "path" "/api/v1/scans/direct" "maxBodySize" $fileUpload "methods" "POST") (dict "path" "/api/v1/uploads" "maxBodySize" $fileUpload "methods" "POST") (dict "path" "/api/v1/monitored-files" "maxBodySize" $fileUpload "methods" "GET POST PUT DELETE PATCH OPTIONS") (dict "path" "/api/v1/cross-domain/file-stream" "maxBodySize" $crossDomain "methods" "POST") -}}
{{- range $locations }}
location {{ .path }} {
    client_max_body_size {{ .maxBodySize }};
    proxy_pass http://api;
    proxy_send_timeout 600s;
    proxy_read_timeout 600s;
    proxy_request_buffering off;
    limit_except {{ .methods }} { deny  all; }
}
{{- end }}
{{- end }}
