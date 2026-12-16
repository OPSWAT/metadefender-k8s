{{/*
Exposure helpers. Names use the mdcore. prefix for this chart.
*/}}

{{- define "mdcore.exposure.mode" -}}
{{- $e := .Values.exposure | default dict -}}
{{- default "none" $e.mode -}}
{{- end -}}

{{/*
Comma-separated substituted hostnames (fromJson cannot unmarshal JSON arrays in this
chart's Helm/sprig combination, so callers use splitList ",").
*/}}
{{- define "mdcore.exposure.hostnamesCSV" -}}
{{- $root := . -}}
{{- $e := $root.Values.exposure | default dict -}}
{{- $defaults := $e.defaults | default dict -}}
{{- $hosts := list -}}
{{- if and $e.routes (gt (len $e.routes) 0) -}}
  {{- range $e.routes -}}
    {{- $rh := .hostnames | default list -}}
    {{- if eq (len $rh) 0 -}}
      {{- $rh = $defaults.hostnames | default list -}}
    {{- end -}}
    {{- range $h := $rh -}}
      {{- $hosts = append $hosts ($h | replace "<APP_NAMESPACE>" $root.Release.Namespace) -}}
    {{- end -}}
  {{- end -}}
{{- else -}}
  {{- range $h := ($defaults.hostnames | default list) -}}
    {{- $hosts = append $hosts ($h | replace "<APP_NAMESPACE>" $root.Release.Namespace) -}}
  {{- end -}}
{{- end -}}
{{- $hosts | uniq | join "," -}}
{{- end -}}

{{- define "mdcore.exposure.gatewayIsDedicated" -}}
{{- $e := .Values.exposure | default dict -}}
{{- $g := $e.gateway | default dict -}}
{{- eq (default "dedicated" $g.mode) "dedicated" -}}
{{- end -}}

{{- define "mdcore.exposure.backendName" -}}
{{- $e := .Values.exposure | default dict -}}
{{- $d := $e.defaults | default dict -}}
{{- default "md-core" $d.service -}}
{{- end -}}

{{- define "mdcore.exposure.backendPort" -}}
{{- $e := .Values.exposure | default dict -}}
{{- $d := $e.defaults | default dict -}}
{{- default 8008 $d.port -}}
{{- end -}}

{{- define "mdcore.exposure.validate" -}}
{{- $mode := include "mdcore.exposure.mode" . -}}
{{- if not (has $mode (list "none" "ingress" "gateway" "route")) -}}
{{- fail (printf "exposure.mode=%s is not valid. Use one of: none (default, Service only), ingress, gateway, route." $mode) -}}
{{- end -}}
{{- if eq $mode "gateway" -}}
  {{- $e := .Values.exposure | default dict -}}
  {{- $g := $e.gateway | default dict -}}
  {{- if and (eq (default "dedicated" $g.mode) "shared") (not $g.gatewayName) -}}
{{- fail "exposure.mode=gateway with gateway.mode=shared requires exposure.gateway.gatewayName (existing Gateway). Set gatewayName, or use gateway.mode=dedicated." -}}
  {{- end -}}
  {{- if and (eq (default "dedicated" $g.mode) "dedicated") (not $g.className) -}}
{{- fail "exposure.mode=gateway with gateway.mode=dedicated requires exposure.gateway.className (GatewayClass, eg for Envoy Gateway)." -}}
  {{- end -}}
  {{- /*
    TLS checks apply to dedicated mode only: exposure.defaults.tls configures the listeners of the
    Gateway this chart creates, and in shared mode the chart creates no Gateway at all.
  */ -}}
  {{- if eq (default "dedicated" $g.mode) "dedicated" -}}
    {{- $d := $e.defaults | default dict -}}
    {{- $tls := $d.tls | default dict -}}
    {{- $tlsMode := default "None" $tls.mode -}}
    {{- if eq $tlsMode "Passthrough" -}}
{{- fail "exposure.defaults.tls.mode=Passthrough is not supported by this chart. A Passthrough listener hands raw TLS to the backend, which only a TLSRoute can route (Gateway API experimental channel) - this chart renders an HTTPRoute - and MD Core serves plain HTTP on port 8008, so it cannot terminate TLS itself. Use tls.mode=Terminate with a TLS Secret (tls.secret), or tls.mode=providerManaged." -}}
    {{- end -}}
    {{- if not (has $tlsMode (list "None" "Terminate" "providerManaged")) -}}
{{- fail (printf "exposure.defaults.tls.mode=%s is not valid. Use one of: None (HTTP listener only), Terminate (certificate from a TLS Secret), providerManaged (certificate supplied by the Gateway implementation)." $tlsMode) -}}
    {{- end -}}
    {{- if and (eq $tlsMode "providerManaged") (not $tls.options) -}}
{{- fail "exposure.defaults.tls.mode=providerManaged requires exposure.defaults.tls.options: a non-empty map of implementation-specific listener TLS options naming the certificate (GKE regional Gateways: networking.gke.io/cert-manager-certs: <cert>,<cert>). The Gateway API rejects a Terminate listener that has neither certificateRefs nor options, so without it the API server refuses the Gateway. Note that a GKE *global* Gateway takes Certificate Manager through the networking.gke.io/certmap annotation on the Gateway instead - exposure.gateway.annotations, not here." -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- if and (eq $mode "route") (not .Values.core_route) -}}
{{- fail "exposure.mode=route requires the core_route block (see mdcore-openshift.yml)." -}}
{{- end -}}
{{- end -}}
