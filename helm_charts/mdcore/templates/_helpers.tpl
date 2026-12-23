{{/*
Expand the name of the chart.
*/}}
{{- define "mdss.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "mdss.fullname" -}}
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
{{- define "mdss.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "mdss.labels" -}}
helm.sh/chart: {{ include "mdss.chart" . }}
{{ include "mdss.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "mdss.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mdss.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "mdss.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "mdss.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
True when the md-core pod should run DB upgrade in an initContainer.
Requires UPGRADE_DB=true and remote/shared DB mode (MDCORE_DB_MODE=4).
*/}}
{{- define "mdss.upgradeDbInitContainerEnabled" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- and (eq $component.name "md-core") (eq ($root.Values.env.UPGRADE_DB | default "false" | toString) "true") (eq ($root.Values.MDCORE_DB_MODE | toString) "4") -}}
{{- end -}}

{{/*
Resolve the Kubernetes volume used for STORAGE_PATH credential handoff between
the upgrade initContainer and the md-core main container.
Returns a dict: name, mountPath, auto (chart renders emptyDir when true), subPath (optional).
*/}}
{{- define "mdss.mdCoreStoragePathVolume" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- $storagePath := $root.Values.STORAGE_PATH | default "/metadefendercore" -}}
{{- if $component.persistentDir -}}
{{- $subPath := "" -}}
{{- if not (eq $root.Values.storage_provisioner "hostPath") -}}
{{- $subPath = $component.name -}}
{{- end -}}
{{- dict "name" $component.name "mountPath" $component.persistentDir "auto" false "subPath" $subPath | toYaml -}}
{{- else -}}
{{- $volName := "" -}}
{{- range $component.extraVolumeMounts | default list -}}
{{- if eq .mountPath $storagePath -}}
{{- $volName = .name -}}
{{- end -}}
{{- end -}}
{{- if $volName -}}
{{- dict "name" $volName "mountPath" $storagePath "auto" false "subPath" "" | toYaml -}}
{{- else -}}
{{- dict "name" "md-core-shared-storage" "mountPath" $storagePath "auto" true "subPath" "" | toYaml -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The database port, in one place.

It follows MDCORE_DB_PORT, which is the port md-core actually connects to, so there is
nothing to keep in sync. mesh.dbPort is still honoured when an existing values file sets
it, and a single Service port can always override the result with its own appProtocol.
*/}}
{{- define "mdcore.dbPort" -}}
{{- $mesh := default dict .Values.mesh -}}
{{- $mesh.dbPort | default .Values.MDCORE_DB_PORT | default 5432 -}}
{{- end -}}

{{/*
Resolve the Service port appProtocol for one component port.
An explicit port.appProtocol always wins. When mesh.enabled is true and the port
does not set one, derive it: tcp for database components, https when the
component terminates TLS itself, http otherwise. Returns an empty string when
the mesh is off and no explicit value is set, so the field is omitted entirely.
*/}}
{{- define "mdcore.portAppProtocol" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- $port := .port -}}
{{- $mesh := default dict $root.Values.mesh -}}
{{- if $port.appProtocol -}}
{{- $port.appProtocol -}}
{{- else if $mesh.enabled -}}
{{- $tls := default dict $component.tls -}}
{{- $dbPort := include "mdcore.dbPort" $root -}}
{{- /* is_db is not the only way a PostgreSQL port reaches a Service. The shipped
     cloud-sql-proxy component (mdcore-gcloud-sqlproxy-values.yml) exposes 5432
     with no is_db flag, and advertising that as http makes Istio apply HTTP
     handling to database traffic. Treat the configured database port as tcp
     whatever component carries it. */}}
{{- if $component.is_db -}}tcp
{{- else if eq ($port.port | int) ($dbPort | int) -}}tcp
{{- else if $tls.enabled -}}https
{{- else -}}http
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Pod annotations contributed by the mesh configuration.
Only the degraded mode contributes today: mesh.excludeDbFromMesh stops non-database
pods routing their database traffic through the sidecar. That leaves the database
hop unencrypted and needs the matching PeerAuthentication exception rendered by
mesh-template.yml - read the README before enabling it.
*/}}
{{- define "mdcore.meshPodAnnotations" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- $mesh := default dict $root.Values.mesh -}}
{{- if and $mesh.enabled $mesh.excludeDbFromMesh (not $component.is_db) }}
traffic.sidecar.istio.io/excludeOutboundPorts: {{ include "mdcore.dbPort" $root | quote }}
{{- end }}
{{- end -}}

{{/*
Merged pod annotations: mesh-derived, then chart-wide pod_annotations, then
per-component pod_annotations, most specific winning. Merging into a fresh dict
stops sprig's merge mutating .Values between range iterations.
*/}}
{{- define "mdcore.podAnnotations" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- $meshAnn := include "mdcore.meshPodAnnotations" (dict "root" $root "component" $component) | fromYaml -}}
{{- $merged := merge (dict) (default dict $component.pod_annotations) (default dict $root.Values.pod_annotations) (default dict $meshAnn) -}}
{{- range $k, $v := $merged }}
{{ $k }}: {{ $v | quote }}
{{- end }}
{{- end -}}

{{/*
Mesh-contributed pod labels, for example sidecar.istio.io/inject or the ambient
dataplane label. Per-component mesh_pod_labels override the chart-wide ones.
*/}}
{{- define "mdcore.meshPodLabels" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- $mesh := default dict $root.Values.mesh -}}
{{- $merged := dict -}}
{{- if $mesh.enabled -}}
{{- $merged = merge (dict) (default dict $component.mesh_pod_labels) (default dict $mesh.podLabels) -}}
{{- end -}}
{{- range $k, $v := $merged }}
{{ $k }}: {{ $v | quote }}
{{- end }}
{{- end -}}

{{/*
Pod template shared by the Deployment and the StatefulSet of a core component.
Called with (dict "root" $ "component" $component "vct" <bool>); vct=true means the persistentDir
is backed by a StatefulSet volumeClaimTemplate instead of a shared volume.
*/}}
{{- define "mdcore.podTemplate" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- $vct := .vct }}
  template:
    metadata:
      {{- /*
      Roll the md-core pods when a value they read at startup changes. Without these, a values change that only
      touches a ConfigMap or Secret leaves the pod template as it was, so helm upgrade (and Flux / ArgoCD)
      updates the object but not the running pods.
      Hashed: the rendered ConfigMaps (from values only, so the same on every render) and the license key
      value. Not hashed: the generated credentials; ArgoCD renders them at random on every sync, which would
      roll the pods each time, and they only seed the first start anyway.
      The database pods (is_db) get no checksum: they do not use these settings, and rolling postgres-core with
      its RollingUpdate strategy would start a second PostgreSQL on the same ReadWriteOnce volume.
      */}}
      {{- $checksums := "" }}
      {{- if not $component.is_db }}
      {{- $checksums = printf "checksum/config: %s" (include (print $root.Template.BasePath "/config-template.yml") $root | sha256sum | quote) }}
      {{- if contains "mdcore-license-key" (toYaml $component.env) }}
      {{- $checksums = printf "%s\nchecksum/license-key: %s" $checksums (default "" $root.Values.mdcore_license_key | sha256sum | quote) }}
      {{- end }}
      {{- end }}
      {{- $podAnnotations := include "mdcore.podAnnotations" (dict "root" $root "component" $component) | trim }}
      {{- if or $checksums $podAnnotations }}
      annotations:
        {{- with $checksums }}
        {{- . | nindent 8 }}
        {{- end }}
        {{- with $podAnnotations }}
        {{- . | nindent 8 }}
        {{- end }}
      {{- end }}
      labels:
        app: {{ $component.name | quote }}
        product: mdcore
        {{- if $component.extra_labels }}
          {{- toYaml $component.extra_labels | nindent 8 }}
        {{- end }}
        {{- $meshPodLabels := include "mdcore.meshPodLabels" (dict "root" $root "component" $component) | trim }}
        {{- if $meshPodLabels }}
        {{- $meshPodLabels | nindent 8 }}
        {{- end }}
    spec:
      {{- $upgradeDbInit := include "mdss.upgradeDbInitContainerEnabled" (dict "root" $root "component" $component) | trim }}
      {{- $storageVol := dict }}
      {{- if eq $upgradeDbInit "true" }}
      {{- $storageVol = include "mdss.mdCoreStoragePathVolume" (dict "root" $root "component" $component) | fromYaml }}
      {{- end }}
      {{- $autoStorageVolume := and (eq $upgradeDbInit "true") $storageVol.auto }}
      containers:
        - envFrom:
            - configMapRef:
                name: mdcore-env
            {{- if $root.Values.env }}
            - configMapRef:
                name: {{ printf "%s-config" $root.Release.Name }}
            {{- end }}
          {{ if $component.custom_repo -}}
          image: {{ printf "%s/%s:%s" $root.Values.core_docker_repo $component.image $root.Values.BRANCH | quote }}
          {{- else -}}
          image: {{ $component.image | quote }}
          {{- end }}
          imagePullPolicy: {{ $root.Values.imagePullPolicy }}
          {{- $injectIgnitionJSON := and $root.Values.IGNITION_JSON (eq $component.name "md-core") }}
          {{- if or $component.env $injectIgnitionJSON (eq $upgradeDbInit "true") }}
          env:
            {{- if $component.env }}
            {{- toYaml $component.env | nindent 12 }}
            {{- end }}
            {{- if $injectIgnitionJSON }}
            - name: IGNITION_JSON
              valueFrom:
                secretKeyRef:
                  name: mdcore-stack-configs
                  key: IGNITION_JSON
            {{- end }}
            {{- if eq $upgradeDbInit "true" }}
            - name: UPGRADE_DB_SKIP
              value: "true"
            {{- end }}
          {{- end }}
          name: {{ $component.name | quote }}
          {{- if $component.ports }}
          ports:
          {{- range $component.ports }}
            - containerPort: {{ .port }}
          {{- end }}
          {{- end }}
          {{- if $component.livenessProbe }}
          livenessProbe:
            {{- toYaml $component.livenessProbe | nindent 12 }}
          {{- end }}
          {{- if $component.startupProbe }}
          startupProbe:
            {{- toYaml $component.startupProbe | nindent 12 }}
          {{- end }}
          {{- if $component.readinessProbe }}
          readinessProbe:
            {{- toYaml $component.readinessProbe | nindent 12 }}
          {{- end }}
          {{- if $component.command }}
          command: 
            {{- toYaml $component.command | nindent 12 }}
          {{- end }}
          {{- if $component.args }}
          args:
            {{- toYaml $component.args | nindent 12 }}
          {{- end }}
          {{- if $component.securityContext }}
          securityContext:
            {{- toYaml $component.securityContext | nindent 12 }}
          {{- end }}
          {{- $tls := default dict $component.tls }}
          {{- if (or $component.mountConfig $tls.enabled $component.persistentDir $component.extraVolumeMounts $autoStorageVolume)}}
          volumeMounts:
            {{- if $component.mountConfig }}
            - name: {{ $component.mountConfig.configName }}
              mountPath: {{ $component.mountConfig.mountPath }}
              subPath: {{ $component.mountConfig.subPath }}
            {{ end }}
            {{- if $tls.enabled }}
            - name: {{ $component.tls.certSecret }}
              mountPath: {{ $root.Values.MDCORE_CERT_PATH }}/mdcore.crt
              subPath: {{ $component.tls.certSecretSubPath }}
            - name: {{ $component.tls.certKeySecret }}
              mountPath: {{ $root.Values.MDCORE_CERT_PATH }}/mdcore.key
              subPath: {{ $component.tls.certKeySecretSubPath }}
            {{ end }}
            {{- if $component.persistentDir }}
            - name: {{ $component.name }}
              mountPath: {{ $component.persistentDir }}
              {{- if and (not $vct) (not (eq $root.Values.storage_provisioner "hostPath")) }}
              subPath: {{ $component.name }}
              {{- end }}
            {{ end }}
            {{- if $autoStorageVolume }}
            - name: {{ $storageVol.name }}
              mountPath: {{ $storageVol.mountPath }}
            {{- end }}
            {{- if $component.extraVolumeMounts }}
              {{- toYaml $component.extraVolumeMounts | nindent 12 }}
            {{- end }}
          {{- end }}
          {{- if $component.resources }}
          resources:
            {{- toYaml $component.resources | nindent 12 }}
          {{- end }}
          {{- if $component.sidecars }}
            {{- toYaml $component.sidecars | nindent 8 }}
          {{- end }}
      {{- /* With the built-in database (MDCORE_DB_TYPE: local) PostgreSQL starts inside the md-core
             container itself, so a check-db-ready initContainer would wait forever: leave it out. */}}
      {{- $initContainers := $component.initContainers | default list }}
      {{- if eq ($root.Values.MDCORE_DB_TYPE | toString) "local" }}
      {{- $kept := list }}
      {{- range $initContainers }}
      {{- if ne (.name | toString) "check-db-ready" }}
      {{- $kept = append $kept . }}
      {{- end }}
      {{- end }}
      {{- $initContainers = $kept }}
      {{- end }}
      {{- if or $initContainers (eq $upgradeDbInit "true") }}
      initContainers:
        {{- if $initContainers }}
        {{- toYaml $initContainers | nindent 8 }}
        {{- end }}
        {{- if eq $upgradeDbInit "true" }}
        - name: upgrade-db
          {{ if $component.custom_repo -}}
          image: {{ printf "%s/%s:%s" $root.Values.core_docker_repo $component.image $root.Values.BRANCH | quote }}
          {{- else -}}
          image: {{ $component.image | quote }}
          {{- end }}
          imagePullPolicy: {{ $root.Values.imagePullPolicy }}
          envFrom:
            - configMapRef:
                name: mdcore-env
            {{- if $root.Values.env }}
            - configMapRef:
                name: {{ printf "%s-config" $root.Release.Name }}
            {{- end }}
          env:
            - name: MDCORE_RUN_MODE
              value: "upgrade-only"
            - name: DB_USER
              valueFrom:
                secretKeyRef:
                  name: mdcore-postgres-cred
                  key: user
            - name: DB_PWD
              valueFrom:
                secretKeyRef:
                  name: mdcore-postgres-cred
                  key: password
            - name: APIKEY
              valueFrom:
                secretKeyRef:
                  name: mdcore-api-key
                  key: value
          {{- if $component.securityContext }}
          securityContext:
            {{- toYaml $component.securityContext | nindent 12 }}
          {{- end }}
          volumeMounts:
            - name: {{ $storageVol.name }}
              mountPath: {{ $storageVol.mountPath }}
              {{- if $storageVol.subPath }}
              subPath: {{ $storageVol.subPath }}
              {{- end }}
        {{- end }}
      {{- end }}
      restartPolicy: Always
      {{- if $root.Values.imagePullSecrets }}
      imagePullSecrets:
        {{- toYaml $root.Values.imagePullSecrets | nindent 8 }}
      {{- end }}
      {{- if $component.customPodDefinitions }}
        {{- toYaml $component.customPodDefinitions | nindent 6 }}
      {{- end }}
      {{- $sharedPersistentVolume := and $component.persistentDir (not $vct) }}
      {{- if (or $component.mountConfig $tls.enabled $sharedPersistentVolume $component.extraVolumes $autoStorageVolume )}}
      volumes:
        {{- if $component.mountConfig }}
        - name: {{ $component.mountConfig.configName }}
          configMap:
            name: {{ $component.mountConfig.configName }}
        {{ end }} 
        {{- if $tls.enabled }}
        - name: {{ $component.tls.certSecret }}
          secret:
            secretName: {{ $component.tls.certSecret }}
            defaultMode: 0755
        - name: {{ $component.tls.certKeySecret }}
          secret:
            secretName: {{ $component.tls.certKeySecret }}
            defaultMode: 0755
        {{ end }}
        {{- if $sharedPersistentVolume }}
        {{- if eq $root.Values.storage_provisioner "hostPath" }}
        - name: {{ $component.name }}
          hostPath:
            path: {{ printf "/%s/%s" ( $root.Values.hostPathPrefix | replace "<APP_NAMESPACE>" $root.Release.Namespace) $component.name }}
            type: DirectoryOrCreate
        {{ else }}
        - name: {{ $component.name }}
          persistentVolumeClaim:
            {{- if $component.storage_name }}
            claimName: {{ printf "%s" $component.storage_name }}
            {{ else }}
            claimName: {{ printf "%s" $root.Values.storage_name }}
            {{ end }}
        {{ end }}
        {{ end }}
        {{- if $autoStorageVolume }}
        - name: {{ $storageVol.name }}
          emptyDir: {}
        {{- end }}
        {{- if $component.extraVolumes -}}
          {{- range $volumeLabel, $volume := $component.extraVolumes }}
        -
            {{- toYaml $volume | nindent 10 }}
          {{- end }}
        {{- end }}
      {{- end }}
{{- end }}
