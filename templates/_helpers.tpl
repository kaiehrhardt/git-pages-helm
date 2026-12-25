{{- define "git-pages.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/* Truncated to 38 characters to leave room for suffixes (CronJob names are limited to 52). */}}
{{- define "git-pages.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 38 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 38 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 38 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "git-pages.selectorLabels" -}}
app.kubernetes.io/name: {{ include "git-pages.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "git-pages.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{ include "git-pages.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "git-pages.image" -}}
{{- printf "%s:%s" .Values.image.repository (.Values.image.tag | default .Chart.AppVersion) }}
{{- end }}

{{- define "git-pages.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "git-pages.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Render a dict as TOML. Helm's own `toToml` prints every number from values.yaml as a float
(`7.0`, `1.048576e+06`), which git-pages rejects for integer settings. JSON scalars and arrays
of scalars are valid TOML, so only tables need special handling.
Usage: include "git-pages.toml" (dict "path" "" "table" $dict)
*/}}
{{- define "git-pages.toml" -}}
{{- $path := .path }}
{{- $table := .table }}
{{- range $key, $value := $table }}
{{- $isTables := and (kindIs "slice" $value) $value (kindIs "map" (first (default (list "") $value))) }}
{{- if not (or (kindIs "invalid" $value) (kindIs "map" $value) $isTables) }}
{{ $key }} = {{ toRawJson $value }}
{{- end }}
{{- end }}
{{- range $key, $value := $table }}
{{- if kindIs "map" $value }}

[{{ $path }}{{ $key }}]
{{- include "git-pages.toml" (dict "path" (printf "%s%s." $path $key) "table" $value) }}
{{- else if and (kindIs "slice" $value) $value }}
{{- if kindIs "map" (first $value) }}
{{- range $value }}

[[{{ $path }}{{ $key }}]]
{{- include "git-pages.toml" (dict "path" (printf "%s%s." $path $key) "table" .) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/* The bundled RustFS implies S3 storage. */}}
{{- define "git-pages.storageType" -}}
{{- ternary "s3" .Values.storage.type .Values.rustfs.enabled }}
{{- end }}

{{/*
Effective S3 settings, either from `storage.s3` or derived from the bundled RustFS.
Usage: include "git-pages.s3" . | fromYaml
*/}}
{{- define "git-pages.s3" -}}
{{- $s3 := .Values.storage.s3 }}
{{- if .Values.rustfs.enabled }}
{{- /* Evaluated in the context of the subchart, so that its name overrides are respected. */}}
{{- $rustfs := .Subcharts.rustfs }}
{{- toYaml (dict
  "endpoint" (printf "%s-svc:%d" (include "rustfs.fullname" $rustfs) (int $rustfs.Values.service.endpoint.port))
  "region" ($rustfs.Values.config.rustfs.region | default "us-east-1")
  "bucket" ($s3.bucket | default "git-pages")
  "insecure" true
  "bucketLookup" "path"
  "secretName" (include "rustfs.secretName" $rustfs)
  "secretKeys" (dict "accessKeyId" "RUSTFS_ACCESS_KEY" "secretAccessKey" "RUSTFS_SECRET_KEY")) }}
{{- else }}
{{- $secretName := printf "%s-s3" (include "git-pages.fullname" .) }}
{{- $secretKeys := dict "accessKeyId" "access-key-id" "secretAccessKey" "secret-access-key" }}
{{- if $s3.existingSecret }}
{{- $secretName = $s3.existingSecret }}
{{- $secretKeys = $s3.existingSecretKeys }}
{{- end }}
{{- toYaml (dict
  "endpoint" $s3.endpoint
  "region" $s3.region
  "bucket" $s3.bucket
  "insecure" $s3.insecure
  "bucketLookup" $s3.bucketLookup
  "secretName" $secretName
  "secretKeys" $secretKeys) }}
{{- end }}
{{- end }}

{{- define "git-pages.config" -}}
{{- $server := dict
  "pages" "tcp/:3000"
  "proxy" (ternary "tcp/:3001" "tcp/localhost:3001" .Values.service.exposeDomainCheck)
  "metrics" "tcp/:3002" }}
{{- $storage := dict "type" (include "git-pages.storageType" .) }}
{{- if eq $storage.type "s3" }}
{{- with include "git-pages.s3" . | fromYaml }}
{{- $_ := set $storage "s3" (dict
  "endpoint" .endpoint
  "region" .region
  "bucket" .bucket
  "insecure" .insecure
  "bucket-lookup" .bucketLookup) }}
{{- end }}
{{- else }}
{{- $_ := set $storage "fs" (dict "root" "/app/data") }}
{{- end }}
{{- $config := mergeOverwrite (deepCopy .Values.config) (dict "server" $server "storage" $storage) }}
{{- include "git-pages.toml" (dict "path" "" "table" $config) | trim }}
{{- end }}

{{- define "git-pages.claimName" -}}
{{- .Values.storage.fs.persistence.existingClaim | default (printf "%s-data" (include "git-pages.fullname" .)) }}
{{- end }}

{{- define "git-pages.s3Env" -}}
{{- if eq (include "git-pages.storageType" .) "s3" }}
{{- $s3 := include "git-pages.s3" . | fromYaml }}
- name: PAGES_STORAGE_S3_ACCESS_KEY_ID
  valueFrom:
    secretKeyRef:
      name: {{ $s3.secretName }}
      key: {{ $s3.secretKeys.accessKeyId }}
- name: PAGES_STORAGE_S3_SECRET_ACCESS_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $s3.secretName }}
      key: {{ $s3.secretKeys.secretAccessKey }}
{{- end }}
{{- end }}

{{/* Volumes and mounts shared by the server and the maintenance jobs. */}}
{{- define "git-pages.volumes" -}}
- name: config
  configMap:
    name: {{ include "git-pages.fullname" . }}
- name: tmp
  emptyDir: {}
{{- if eq (include "git-pages.storageType" .) "fs" }}
- name: data
  {{- if .Values.storage.fs.persistence.enabled }}
  persistentVolumeClaim:
    claimName: {{ include "git-pages.claimName" . }}
  {{- else }}
  emptyDir: {}
  {{- end }}
{{- end }}
{{- end }}

{{- define "git-pages.volumeMounts" -}}
- name: config
  mountPath: /app/config.toml
  subPath: config.toml
  readOnly: true
# Repositories are cloned here during updates.
- name: tmp
  mountPath: /tmp
{{- if eq (include "git-pages.storageType" .) "fs" }}
- name: data
  mountPath: /app/data
{{- end }}
{{- end }}

{{- define "git-pages.validate" -}}
{{- $fs := .Values.storage.fs.persistence }}
{{- $s3 := .Values.storage.s3 }}
{{- $configS3 := dig "storage" "s3" dict .Values.config }}
{{- if or (hasKey $configS3 "access-key-id") (hasKey $configS3 "secret-access-key") }}
{{- fail "config.storage.s3 must not contain credentials; use storage.s3.accessKeyId/secretAccessKey or storage.s3.existingSecret" }}
{{- end }}
{{- if .Values.rustfs.enabled }}
{{- if or $s3.endpoint $s3.accessKeyId $s3.secretAccessKey $s3.existingSecret }}
{{- fail "rustfs.enabled sets the S3 endpoint and credentials itself; of storage.s3, only bucket can be used with it" }}
{{- end }}
{{- if or .Values.rustfs.tls.enabled .Values.rustfs.mtls.enabled }}
{{- fail "rustfs.tls and rustfs.mtls are not supported; git-pages talks to the bundled RustFS over plain HTTP" }}
{{- end }}
{{- if eq (include "git-pages.fullname" .) (include "rustfs.fullname" .Subcharts.rustfs) }}
{{- fail "git-pages and RustFS would use the same resource names; set fullnameOverride or rustfs.fullnameOverride" }}
{{- end }}
{{- else if eq .Values.storage.type "s3" }}
{{- if not (and $s3.endpoint $s3.bucket) }}
{{- fail "storage.type=s3 requires storage.s3.endpoint and storage.s3.bucket" }}
{{- end }}
{{- if contains "://" $s3.endpoint }}
{{- fail "storage.s3.endpoint must not include a scheme; use storage.s3.insecure for plain HTTP" }}
{{- end }}
{{- if not (or $s3.existingSecret (and $s3.accessKeyId $s3.secretAccessKey)) }}
{{- fail "storage.type=s3 requires storage.s3.existingSecret, or both storage.s3.accessKeyId and storage.s3.secretAccessKey" }}
{{- end }}
{{- else if eq .Values.storage.type "fs" }}
{{- if and (gt (int .Values.replicaCount) 1) (not (and $fs.enabled (has "ReadWriteMany" $fs.accessModes))) }}
{{- fail "replicaCount > 1 requires storage.type=s3, or persistence with the ReadWriteMany access mode" }}
{{- end }}
{{- if and (not $fs.enabled) (or .Values.maintenance.expireSites.enabled .Values.maintenance.expireAudit.enabled) }}
{{- fail "maintenance jobs require persistent storage" }}
{{- end }}
{{- else }}
{{- fail (printf "storage.type must be 'fs' or 's3', not %q" .Values.storage.type) }}
{{- end }}
{{- if gt (int .Values.replicaCount) 63 }}
{{- fail "replicaCount must be at most 63 (limit of audit node IDs)" }}
{{- end }}
{{- if and .Values.caddy.enabled (or .Values.ingress.enabled .Values.httpRoute.enabled) }}
{{- fail "caddy.enabled terminates TLS itself and cannot be combined with ingress or httpRoute" }}
{{- end }}
{{- if and .Values.ingress.enabled (not .Values.ingress.hosts) }}
{{- fail "ingress.enabled requires ingress.hosts" }}
{{- end }}
{{- if and .Values.gateway.enabled (not .Values.httpRoute.enabled) }}
{{- fail "gateway.enabled requires httpRoute.enabled" }}
{{- end }}
{{- if and .Values.gateway.enabled (not (and .Values.gateway.className .Values.gateway.listeners)) }}
{{- fail "gateway.enabled requires gateway.className and gateway.listeners" }}
{{- end }}
{{- if and .Values.httpRoute.enabled (not (or .Values.httpRoute.parentRefs .Values.gateway.enabled)) }}
{{- fail "httpRoute.enabled requires httpRoute.parentRefs or gateway.enabled" }}
{{- end }}
{{- end }}
