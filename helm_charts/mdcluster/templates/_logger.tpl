{{/* Prints "true" for an RFC 4291 text address: hex groups, at most one "::", optional dotted IPv4 tail. */}}
{{- define "mdcls.ipv6Valid" -}}
{{- $ip := . -}}
{{- $compressed := contains "::" $ip -}}
{{- $ok := and (not (contains ":::" $ip)) (le (len (splitList "::" $ip)) 2) -}}
{{- if and $ok (not $compressed) -}}
{{- $ok = not (or (hasPrefix ":" $ip) (hasSuffix ":" $ip)) -}}
{{- end -}}
{{- if and $ok $compressed -}}
{{- $ok = not (or (and (hasPrefix ":" $ip) (not (hasPrefix "::" $ip))) (and (hasSuffix ":" $ip) (not (hasSuffix "::" $ip)))) -}}
{{- end -}}
{{- $groups := 0 -}}
{{- $parts := splitList ":" $ip -}}
{{- range $i, $g := $parts -}}
{{- if eq $g "" -}}
{{- if not $compressed -}}{{- $ok = false -}}{{- end -}}
{{- else if and (eq $i (sub (len $parts) 1)) (contains "." $g) -}}
{{- $octet := "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])" -}}
{{- if regexMatch (printf "^%s(\\.%s){3}$" $octet $octet) $g -}}
{{- $groups = add $groups 2 -}}
{{- else -}}
{{- $ok = false -}}
{{- end -}}
{{- else if regexMatch "^[0-9A-Fa-f]{1,4}$" $g -}}
{{- $groups = add $groups 1 -}}
{{- else -}}
{{- $ok = false -}}
{{- end -}}
{{- end -}}
{{- if $compressed -}}
{{- if gt $groups 7 -}}{{- $ok = false -}}{{- end -}}
{{- else if ne $groups 8 -}}
{{- $ok = false -}}
{{- end -}}
{{- if $ok -}}true{{- end -}}
{{- end -}}

{{- define "mdcls.loggerServerValidate" -}}
{{- $text := toString .url -}}
{{- if or (not (kindIs "string" .url)) (not (regexMatch "^(udp|tcp|tcps)://(\\[[0-9A-Fa-f:.]+\\]|[A-Za-z0-9._-]+):[0-9]{1,5}$" $text)) -}}
{{- fail (printf "%s: must be udp|tcp|tcps://<host>:<port>, got %q" .path $text) -}}
{{- end -}}
{{- if contains "://[" $text -}}
{{- $ip := regexReplaceAll "^[a-z]+://\\[(.*)\\]:[0-9]+$" $text "${1}" -}}
{{- if not (include "mdcls.ipv6Valid" $ip) -}}
{{- fail (printf "%s: %q is not a valid IPv6 address" .path $ip) -}}
{{- end -}}
{{- end -}}
{{- $port := regexReplaceAll "^.*:([0-9]+)$" $text "${1}" | atoi -}}
{{- if or (lt $port 1) (gt $port 65535) -}}
{{- fail (printf "%s: port must be 1-65535, got %d" .path $port) -}}
{{- end -}}
{{- end -}}

{{- define "mdcls.loggerOutputValidate" -}}
{{- $path := .path -}}
{{- if not (kindIs "invalid" .output) -}}
{{- if not (kindIs "map" .output) -}}
{{- fail (printf "%s: must be a map with servers, level and/or allowSelfSignedCert" $path) -}}
{{- end -}}
{{- $fields := list "servers" "level" "allowSelfSignedCert" -}}
{{- $levels := list "dump" "debug" "extinfo" "info" "warning" "error" -}}
{{- range $field, $value := .output -}}
{{- $p := printf "%s.%s" $path $field -}}
{{- if not (has $field $fields) -}}
{{- fail (printf "%s: unknown field; allowed: %s" $p (join ", " $fields)) -}}
{{- end -}}
{{- $text := toString $value -}}
{{- if kindIs "invalid" $value -}}
{{- else if eq $field "servers" -}}
{{- if not (kindIs "slice" $value) -}}
{{- fail (printf "%s: must be a list of udp|tcp|tcps://<host>:<port> URLs" $p) -}}
{{- end -}}
{{- if gt (len $value) 16 -}}
{{- fail (printf "%s: at most 16 servers, got %d" $p (len $value)) -}}
{{- end -}}
{{- range $i, $url := $value -}}
{{- include "mdcls.loggerServerValidate" (dict "path" (printf "%s[%d]" $p $i) "url" $url) -}}
{{- end -}}
{{- else if eq $text "" -}}
{{- else if eq $field "level" -}}
{{- if not (has (lower $text) $levels) -}}
{{- fail (printf "%s: must be one of %s, got %q" $p (join ", " $levels) $text) -}}
{{- end -}}
{{- else if not (has (lower $text) (list "true" "false")) -}}
{{- fail (printf "%s: must be true or false, got %q" $p $text) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "mdcls.loggerEntryValidate" -}}
{{- $path := .path -}}
{{- if not (kindIs "map" .entry) -}}
{{- fail (printf "%s: must be a map of logger fields" $path) -}}
{{- end -}}
{{- $fields := list "syslog" "splunk" "logFormat" -}}
{{- $formats := list "default" "cef" "rfc5424" "rfc3164" -}}
{{- range $field, $value := .entry -}}
{{- $p := printf "%s.%s" $path $field -}}
{{- if not (has $field $fields) -}}
{{- fail (printf "%s: unknown field; allowed: %s" $p (join ", " $fields)) -}}
{{- end -}}
{{- if eq $field "logFormat" -}}
{{- $text := toString $value -}}
{{- if and (not (kindIs "invalid" $value)) (ne $text "") (not (has (lower $text) $formats)) -}}
{{- fail (printf "%s: must be one of %s, got %q" $p (join ", " $formats) $text) -}}
{{- end -}}
{{- else -}}
{{- include "mdcls.loggerOutputValidate" (dict "path" $p "output" $value) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* JSON for LOGGER_CONFIG, or empty when neither default nor types is set (Control Center leaves the logger setting alone). */}}
{{- define "mdcls.loggerConfig" -}}
{{- $logger := . | default dict -}}
{{- if not (kindIs "map" $logger) -}}
{{- fail "control-center.logger: must be a map with default and/or types" -}}
{{- end -}}
{{- range $key, $_ := $logger -}}
{{- if not (has $key (list "default" "types")) -}}
{{- fail (printf "control-center.logger.%s: unknown key; use default and types" $key) -}}
{{- end -}}
{{- end -}}
{{- if or (hasKey $logger "default") (hasKey $logger "types") -}}
{{- range $key := list "default" "types" -}}
{{- $value := index $logger $key -}}
{{- if and (hasKey $logger $key) (not (kindIs "invalid" $value)) (not (kindIs "map" $value)) -}}
{{- fail (printf "control-center.logger.%s: must be a map" $key) -}}
{{- end -}}
{{- end -}}
{{- include "mdcls.loggerEntryValidate" (dict "path" "control-center.logger.default" "entry" ($logger.default | default dict)) -}}
{{- $types := $logger.types | default dict -}}
{{- if not (kindIs "map" $types) -}}
{{- fail "control-center.logger.types: must be a map of <type>: <fields>" -}}
{{- end -}}
{{- $knownTypes := list "ometascan" "api-gateway" "callback-service" "download-service" "control-center" "identity-service" "filestorage" "worker" -}}
{{- range $type, $entry := $types -}}
{{- if not (has $type $knownTypes) -}}
{{- fail (printf "control-center.logger.types.%s: unknown type; allowed: %s" $type (join ", " $knownTypes)) -}}
{{- end -}}
{{- include "mdcls.loggerEntryValidate" (dict "path" (printf "control-center.logger.types.%s" $type) "entry" $entry) -}}
{{- end -}}
{{- toJson $logger -}}
{{- end -}}
{{- end -}}
