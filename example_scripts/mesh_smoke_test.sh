#!/usr/bin/env bash
# Smoke test for MD Core running under a service mesh.
#
# Checks, in order:
#   1. every mdcore pod reached Ready (so the check-db-ready initContainer cleared)
#   2. the proxy is a NATIVE sidecar, i.e. an initContainer with restartPolicy Always
#      (sidecar mode only; ambient injects nothing into the pod)
#   3. mTLS is actually enforced: a STRICT policy must APPLY to the database, and an
#      UNMESHED pod must then be refused by it
#   4. /readyz answers through the mesh, from a SEPARATE meshed client, via the Service
#   5. a real file scan completes through the REST API, from that same client
#
# What needs a licence, measured rather than assumed: an unlicensed MD Core DOES start
# and DOES serve REST (/version, /stat/engines and /admin/license all answer 200), but
# /readyz returns 503 and POST /file returns 500 "License is expired". So without a
# licence, step 1 fails as well as step 5 - and because the pod never goes Ready, its
# Service has no endpoints, so nothing routes through a Gateway either.
#
# Steps 2-4 still prove the mesh plumbing on an unlicensed Core: sidecar ordering,
# STRICT enforcement and appProtocol are all independent of the licence.
#
# Everything in steps 4 and 5 is issued from a throwaway `mesh-client` pod against the
# md-core SERVICE. Running curl inside the md-core container instead would reach Core over
# loopback, which no mesh captures - so it answers 200 even when mesh policy blocks every
# request arriving at the Service, and proves nothing about the mesh.
#
# This script FAILS rather than skips when it cannot find the mesh. A healthy MD Core with
# no mesh at all must not report success, so step 2 insists on positive evidence of
# enrollment (a native sidecar, a classic sidecar, or an ambient marker) and step 3 insists
# that an unmeshed pod is actually refused by the database - including by a STRICT policy
# inherited from the mesh-wide root namespace, which this namespace cannot see.
#
# Usage:
#   ./mesh_smoke_test.sh <namespace> [kube-context]
#
# Environment (all optional):
#   CORE_URL        full base URL of MD Core, overriding the derived one, e.g.
#                   https://md-core:8008. Derived from the Service appProtocol otherwise.
#   CORE_CA_SECRET  name of a Secret in <namespace> holding the CA that signed MD Core's
#                   certificate. Mounted into the client pod and passed to curl --cacert.
#   CORE_CA_KEY     key inside that Secret (default ca.crt).
#   CORE_INSECURE   set to 1 to use curl -k over HTTPS when no CA Secret is supplied.
set -uo pipefail

NS="${1:?usage: mesh_smoke_test.sh <namespace> [kube-context]}"
CTX="${2:-}"
KCTL=(kubectl -n "$NS")
[ -n "$CTX" ] && KCTL=(kubectl --context="$CTX" -n "$NS")

pass=0; fail=0; skip=0
ok()   { echo "  PASS  $*"; pass=$((pass+1)); }
no()   { echo "  FAIL  $*"; fail=$((fail+1)); }
meh()  { echo "  SKIP  $*"; skip=$((skip+1)); }
step() { echo; echo "== $* =="; }

step "1. pods Ready"
if "${KCTL[@]}" wait --for=condition=ready pod -l product=mdcore --timeout=600s >/dev/null 2>&1; then
  ok "all mdcore pods Ready"
else
  no "pods did not reach Ready in 600s"
  echo "--- pod state ---"
  "${KCTL[@]}" get pods -l product=mdcore
  echo "--- if md-core is stuck in Init, this is the check-db-ready deadlock:"
  echo "    the sidecar is not a native sidecar, so the initContainer has no mesh"
  echo "    and STRICT mTLS refuses its connection. Needs k8s >=1.33 AND Istio >=1.27"
  echo "    (below either, Istio installed with ENABLE_NATIVE_SIDECARS=true), or"
  echo "    ambient mode, or mesh.excludeDbFromMesh (see mdcore-README.md)."
  "${KCTL[@]}" logs -l app=md-core -c check-db-ready --tail=5 2>/dev/null
  echo "--- if md-core is Running but never Ready, check the database credentials:"
  echo "    a reused hostPath PGDATA keeps the OLD password while the chart"
  echo "    generates a new one, which looks like a mesh fault but is not."
  "${KCTL[@]}" logs -l app=postgres-core -c postgres-core --tail=3 2>/dev/null \
    | grep -i "password authentication failed" && \
    echo "    ^ that is the stale-PGDATA case: wipe the host path or pin db_password."
fi

step "2. mesh enrollment"
# "No istio-proxy" is NOT a pass. Ambient and "injection was never enabled" look identical
# from inside the pod spec unless the ambient markers are read, and only one of the two is
# a meshed deployment - so tell them apart and fail on the second.
POD="$("${KCTL[@]}" get pod -l app=md-core -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
if [ -z "$POD" ]; then
  no "no md-core pod found"
else
  NATIVE="$("${KCTL[@]}" get pod "$POD" \
    -o jsonpath='{.spec.initContainers[?(@.name=="istio-proxy")].restartPolicy}' 2>/dev/null)"
  SIDECAR="$("${KCTL[@]}" get pod "$POD" \
    -o jsonpath='{.spec.containers[?(@.name=="istio-proxy")].name}' 2>/dev/null)"
  # Ambient enrollment leaves nothing in the pod's container list. The evidence is the
  # namespace label that ztunnel acts on, or the redirection annotation the CNI writes.
  NSMODE="$(kubectl ${CTX:+--context=$CTX} get ns "$NS" \
    -o jsonpath='{.metadata.labels.istio\.io/dataplane-mode}' 2>/dev/null)"
  PODAMBIENT="$("${KCTL[@]}" get pod "$POD" \
    -o jsonpath='{.metadata.annotations.ambient\.istio\.io/redirection}' 2>/dev/null)"
  if [ "$NATIVE" = "Always" ]; then
    ok "istio-proxy is a native sidecar (initContainer, restartPolicy=Always)"
  elif [ -n "$SIDECAR" ]; then
    # A classic sidecar is only a fault when the chart is relying on the mesh for the
    # database hop. With excludeDbFromMesh set, the operator has deliberately chosen the
    # documented degraded mode for exactly this case, so report it rather than fail it.
    if grep -q excludeOutboundPorts \
         <<< "$("${KCTL[@]}" get pod "$POD" -o jsonpath='{.metadata.annotations}' 2>/dev/null)"; then
      meh "istio-proxy is a regular container, but excludeDbFromMesh is set - degraded mode (see mdcore-README.md)"
    else
      no "istio-proxy is a regular container - initContainers run with no mesh"
    fi
  elif [ "$PODAMBIENT" = "enabled" ] || [ "$NSMODE" = "ambient" ]; then
    ok "pod is enrolled in the ambient dataplane (no sidecar is expected there)"
  else
    no "md-core is not in the mesh: no istio-proxy and no ambient marker (label the namespace istio-injection=enabled or istio.io/dataplane-mode=ambient)"
  fi
fi


# ----------------------------------------------------------------------------------
# The meshed client, created once and reused by steps 3, 4 and 5.
#
# It is a SEPARATE pod, not opted out of injection: in sidecar mode it gets a proxy and
# in ambient mode the namespace label covers it, so its traffic traverses the mesh. Step 3
# uses it as the POSITIVE control of the database probe, and steps 4 and 5 drive REST
# through it. Curling localhost inside the md-core container instead would go over
# loopback, which no mesh captures - it answers 200 even when mesh policy refuses
# everything arriving at the Service.
#
# Its image carries curl AND busybox nc and base64, so one pod covers both jobs.
# ----------------------------------------------------------------------------------
CLIENT=mesh-client
CLIENT_READY=0
CLIENT_IMAGE="${CLIENT_IMAGE:-curlimages/curl:8.11.1}"
CA_MOUNT=/etc/mesh-ca
CORE_CA_SECRET="${CORE_CA_SECRET:-}"
CORE_CA_KEY="${CORE_CA_KEY:-ca.crt}"

cleanup_client() { "${KCTL[@]}" delete pod "$CLIENT" --ignore-not-found >/dev/null 2>&1; }
trap cleanup_client EXIT
cleanup_client

CLIENT_VOLUMES=""
if [ -n "$CORE_CA_SECRET" ]; then
  CLIENT_VOLUMES=$(cat <<YAML

      volumeMounts:
        - name: mesh-ca
          mountPath: $CA_MOUNT
          readOnly: true
  volumes:
    - name: mesh-ca
      secret:
        secretName: $CORE_CA_SECRET
YAML
)
fi

cat <<EOF | "${KCTL[@]}" apply -f - >/dev/null 2>&1
apiVersion: v1
kind: Pod
metadata:
  name: $CLIENT
  labels:
    app: mesh-client
spec:
  restartPolicy: Never
  containers:
    - name: $CLIENT
      image: $CLIENT_IMAGE
      command: ["sleep", "900"]$CLIENT_VOLUMES
EOF
if "${KCTL[@]}" wait --for=condition=ready "pod/$CLIENT" --timeout=180s >/dev/null 2>&1; then
  CLIENT_READY=1
else
  # A client that never starts is a FAILURE, not a skip: an image pull, an admission
  # webhook or a broken injection would otherwise leave steps 3-5 untested and the
  # script exiting 0.
  no "meshed client pod did not become Ready - the mesh path could not be tested at all"
  "${KCTL[@]}" get pod "$CLIENT" 2>/dev/null
  "${KCTL[@]}" describe pod "$CLIENT" 2>/dev/null | sed -n '/Events:/,$p' | head -15
fi

cexec() { "${KCTL[@]}" exec "$CLIENT" -c "$CLIENT" -- "$@" 2>/dev/null; }

step "3. mTLS in force"
# A PeerAuthentication merely EXISTING proves nothing: mode DISABLE or PERMISSIVE is not
# enforcement, and a policy whose selector picks some other workload does not cover the
# database at all. Collect the policies that actually apply to postgres-core - those with
# no selector (namespace-wide) plus those selecting its app label - and report them. This
# is INFORMATION ONLY: a mesh-wide STRICT policy lives in the Istio root namespace, which
# this script cannot assume the name of or read. The verdict comes from the probes below,
# which observe the effect rather than the declaration.
DBAPP="$("${KCTL[@]}" get svc postgres-core -o jsonpath='{.spec.selector.app}' 2>/dev/null)"
DBAPP="${DBAPP:-postgres-core}"
PA_RAW="$("${KCTL[@]}" get peerauthentication -o go-template='{{range .items}}{{.metadata.name}}|{{with .spec.selector}}{{with .matchLabels}}{{index . "app"}}{{end}}{{end}}|{{with .spec.mtls}}{{.mode}}{{end}}{{"\n"}}{{end}}' 2>/dev/null)"
PA=""
while IFS='|' read -r pa_name pa_sel pa_mode; do
  [ -z "$pa_name" ] && continue
  if [ -z "$pa_sel" ] || [ "$pa_sel" = "$DBAPP" ]; then
    PA="$PA ${pa_mode:-UNSET}"
  fi
done <<PAEOF
$PA_RAW
PAEOF
PA="${PA# }"
STRICT=0
case " $PA " in *" STRICT "*) STRICT=1 ;; esac
if [ "$STRICT" = "1" ]; then
  echo "  note  a STRICT PeerAuthentication in $NS applies to $DBAPP (modes in scope: $PA)"
elif [ -n "$PA" ]; then
  echo "  note  PeerAuthentication applies to $DBAPP in $NS but no mode is STRICT (modes in scope: $PA)"
else
  echo "  note  no PeerAuthentication in $NS applies to $DBAPP - a mesh-wide policy may still cover it"
fi

# Prove STRICT is actually ENFORCED, not merely declared. Three traps here:
#   * The probe must come from a pod with NO sidecar. An ephemeral debug container shares
#     the target pod's network namespace, so its traffic is captured by that pod's proxy
#     and tells us nothing at all.
#   * A bare "nc -z" connect check cannot tell acceptance from enforcement. Under STRICT the
#     receiving Envoy ACCEPTS the TCP connection and only then drops it, when no mTLS
#     handshake follows - so connect() succeeds either way. We send a real PostgreSQL
#     SSLRequest and count the reply: plaintext Postgres answers 1 byte ('S' or 'N'),
#     while an enforcing proxy returns nothing. Two further details are load-bearing:
#       - the packet is passed as base64 because a "\x00" escape written inline is decoded
#         by YAML into a real NUL byte, and the container then fails to exec at all
#         ("invalid argument");
#       - the connection is held open with a sleep. Piping the packet straight into nc
#         closes stdin at once, and nc tears the socket down before the 1-byte reply
#         arrives - which reads as 0 bytes whether or not STRICT is enforced, so the
#         check would pass for the wrong reason.
#   * "0 bytes" alone is NOT proof. A DNS failure or a refused connection also reads as 0,
#     so the probe reports nc's own exit status next to the byte count: rc!=0 is a
#     transport or setup fault (inconclusive, counted as a failure), rc=0 with 0 bytes is
#     enforcement, rc=0 with >=1 byte is plaintext accepted. Verified in busybox 1.36/1.37
#     against a live Postgres (rc=0 bytes=1), a silent listener (rc=0 bytes=0), an
#     unresolvable host (rc=1) and a closed port (rc=1).
# The negative probe runs whenever postgres-core is reachable as a Service, not only when
# this namespace declares a policy, so an inherited mesh-wide STRICT is covered too. The
# MESHED client runs the identical packet as the positive control: without it, a database
# that is simply down would look exactly like enforcement.
DBPORT="$("${KCTL[@]}" get svc postgres-core -o jsonpath='{.spec.ports[0].port}' 2>/dev/null)"
# No double quotes inside: this string is embedded in a YAML flow scalar below, and
# $? / $(...) must survive to the container's own shell rather than expand here.
# shellcheck disable=SC2016
PROBE_CMD='{ echo AAAACATSFi8= | base64 -d; sleep 4; } | nc -w 6 postgres-core PORT > /tmp/o 2>/dev/null; echo rc=$? bytes=$(wc -c < /tmp/o)'
if [ -z "$DBPORT" ]; then
  meh "no postgres-core Service in $NS - external database, nothing to probe here"
else
  PROBE_CMD="${PROBE_CMD/PORT/$DBPORT}"

  # Positive control first: the same packet from a MESHED client must get its 1 byte back.
  POS=""
  if [ "$CLIENT_READY" = "1" ]; then
    POS="$(cexec sh -c "$PROBE_CMD" | tr -d '\r')"
    case "$POS" in
      "rc=0 bytes=0") no "meshed client got no reply from postgres-core:$DBPORT either - the database path is broken, so the unmeshed probe below proves nothing" ;;
      "rc=0 bytes="*) ok "positive control: the meshed client reaches postgres-core:$DBPORT ($POS)" ;;
      *)              no "positive control failed to run from the meshed client ($POS)" ;;
    esac
  else
    meh "positive control not run - no meshed client"
  fi

  "${KCTL[@]}" delete pod mesh-mtls-probe --ignore-not-found >/dev/null 2>&1
  cat <<EOF | "${KCTL[@]}" apply -f - >/dev/null 2>&1
apiVersion: v1
kind: Pod
metadata:
  name: mesh-mtls-probe
  annotations:
    sidecar.istio.io/inject: "false"
  labels:
    istio.io/dataplane-mode: none
spec:
  restartPolicy: Never
  containers:
    - name: probe
      image: busybox:1.36
      command: ["sh","-c","$PROBE_CMD"]
EOF
  if "${KCTL[@]}" wait --for=jsonpath='{.status.phase}'=Succeeded pod/mesh-mtls-probe \
       --timeout=90s >/dev/null 2>&1; then
    RES="$("${KCTL[@]}" logs mesh-mtls-probe 2>/dev/null | tr -d '\r' | tail -1)"
    EXCLUDED=0
    grep -q excludeOutboundPorts \
      <<< "$("${KCTL[@]}" get pod -l app=md-core \
               -o jsonpath='{.items[0].metadata.annotations}' 2>/dev/null)" && EXCLUDED=1
    case "$RES" in
      "rc=0 bytes=0")
        ok "unmeshed pod connected to $DBPORT and got no reply - STRICT is enforced" ;;
      "rc=0 bytes="*)
        if [ "$EXCLUDED" = "1" ]; then
          echo "  note  unmeshed pod reached $DBPORT ($RES) - expected, excludeDbFromMesh is set"
        else
          no "unmeshed pod got a reply on $DBPORT with no exclusion ($RES) - mTLS is NOT enforced"
        fi ;;
      "rc="*)
        # nc never completed the connection: DNS, routing or a closed port. That is not
        # evidence of enforcement, so it must not pass.
        no "mTLS probe could not reach postgres-core:$DBPORT at all ($RES) - inconclusive, not proof of enforcement" ;;
      *)
        no "mTLS probe returned '$RES' - unexpected, treating as inconclusive" ;;
    esac
  else
    no "mTLS probe pod did not complete - enforcement was not demonstrated"
    "${KCTL[@]}" describe pod mesh-mtls-probe 2>/dev/null | sed -n '/Events:/,$p' | head -10
  fi
  "${KCTL[@]}" delete pod mesh-mtls-probe --ignore-not-found >/dev/null 2>&1
fi

step "4. /readyz through the mesh"
# The backend is not always plain HTTP: core_components.md-core.tls.enabled puts MD Core on
# HTTPS, and the chart then publishes appProtocol: https on the Service port. Derive the
# scheme from that rather than hardcoding http, let CORE_URL override it outright, and fall
# back to the other scheme once before failing, since appProtocol is only set when the mesh
# values are in play. For a private CA, point CORE_CA_SECRET at the Secret holding it.
CORE_SVC="$("${KCTL[@]}" get svc -l app=md-core -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
CORE_SVC="${CORE_SVC:-md-core}"
CORE_PORT="$("${KCTL[@]}" get svc "$CORE_SVC" -o jsonpath='{.spec.ports[0].port}' 2>/dev/null)"
CORE_PORT="${CORE_PORT:-8008}"
CORE_APPPROTO="$("${KCTL[@]}" get svc "$CORE_SVC" -o jsonpath='{.spec.ports[0].appProtocol}' 2>/dev/null)"
CORE_URL_OVERRIDDEN=0
if [ -n "${CORE_URL:-}" ]; then
  CORE_URL_OVERRIDDEN=1
else
  case "$CORE_APPPROTO" in
    https|tls) CORE_URL="https://$CORE_SVC:$CORE_PORT" ;;
    *)         CORE_URL="http://$CORE_SVC:$CORE_PORT" ;;
  esac
fi

# TLS trust for the client: a mounted CA if one was named, otherwise -k with a warning,
# because a private certificate is the normal case for an in-cluster MD Core.
TLS_OPTS=""
case "$CORE_URL" in
  https://*)
    if [ -n "$CORE_CA_SECRET" ]; then
      TLS_OPTS="--cacert $CA_MOUNT/$CORE_CA_KEY"
    elif [ "${CORE_INSECURE:-0}" = "1" ]; then
      TLS_OPTS="-k"
    else
      TLS_OPTS="-k"
      echo "  note  HTTPS backend with no CORE_CA_SECRET - the certificate is NOT verified (curl -k)."
      echo "        Set CORE_CA_SECRET (and CORE_CA_KEY) to check it properly."
    fi ;;
esac

# shellcheck disable=SC2086  # TLS_OPTS is a deliberate word-split option list
try_readyz() { cexec curl -s -o /dev/null -w '%{http_code}' --max-time 15 $TLS_OPTS "$1/readyz"; }

if [ "$CLIENT_READY" = "1" ]; then
  CODE="$(try_readyz "$CORE_URL")"
  if [ "$CODE" != "200" ] && [ "$CORE_URL_OVERRIDDEN" = "0" ]; then
    case "$CORE_URL" in
      http://*)  ALT="https://$CORE_SVC:$CORE_PORT"; ALT_OPTS="-k" ;;
      https://*) ALT="http://$CORE_SVC:$CORE_PORT";  ALT_OPTS="" ;;
    esac
    # shellcheck disable=SC2086
    ALTCODE="$(cexec curl -s -o /dev/null -w '%{http_code}' --max-time 15 $ALT_OPTS "$ALT/readyz")"
    if [ "$ALTCODE" = "200" ]; then
      echo "  note  $CORE_URL did not answer but $ALT did - using it (set CORE_URL to skip this guess)"
      CORE_URL="$ALT"; TLS_OPTS="$ALT_OPTS"; CODE="$ALTCODE"
    fi
  fi
  if [ "$CODE" = "200" ]; then
    ok "/readyz returned 200 through the mesh via $CORE_URL"
  else
    no "/readyz through $CORE_URL returned '${CODE:-no response}'"
    echo "    a 000 here means the request never completed: mesh policy, a missing"
    echo "    Service endpoint, appProtocol telling the proxy the wrong protocol, or"
    echo "    an HTTPS backend reached over http (set CORE_URL)."
  fi
else
  meh "/readyz not checked - no meshed client (already counted as a failure above)"
fi

step "5. file scan through the REST API"
APIKEY="$("${KCTL[@]}" get secret mdcore-api-key -o jsonpath='{.data.value}' 2>/dev/null | base64 -d)"
LICENSED="$("${KCTL[@]}" get secret mdcore-license-key -o jsonpath='{.data.value}' 2>/dev/null | base64 -d)"
# An unconfigured chart does not leave this empty: values.yaml ships
# "<SET_LICENSE_KEY_HERE>" and the secret template can store the bare
# "SET_LICENSE_KEY_HERE". Both mean "no licence" and must take the skip path, or the
# step attempts a scan that can only fail.
case "$LICENSED" in
  ""|"<SET_LICENSE_KEY_HERE>"|"SET_LICENSE_KEY_HERE") LICENSED="" ;;
esac
if [ "$CLIENT_READY" != "1" ]; then
  meh "scan not attempted - no meshed client"
elif [ -z "$LICENSED" ]; then
  meh "no licence key configured - MD Core cannot scan, skipping (steps 2-4 still prove the mesh)"
elif [ -z "$APIKEY" ]; then
  meh "no mdcore-api-key secret found"
else
  # POST /file takes the raw file as the request body with a filename header.
  # A multipart form (curl -F) is a DIFFERENT endpoint and returns a batch_id, not a data_id.
  DATA_ID="$(cexec sh -c \
    "echo 'mesh smoke test' > /tmp/mesh-smoke.txt && curl -s --max-time 30 $TLS_OPTS \
     -H 'apikey: $APIKEY' -H 'filename: mesh-smoke.txt' \
     --data-binary @/tmp/mesh-smoke.txt $CORE_URL/file" \
    | sed -n 's/.*"data_id"[: ]*"\([^"]*\)".*/\1/p')"
  if [ -z "$DATA_ID" ]; then
    no "upload through $CORE_URL did not return a data_id"
  else
    ok "uploaded through the mesh, data_id=$DATA_ID"
    scanned=0
    for _ in $(seq 1 45); do
      # shellcheck disable=SC2086  # TLS_OPTS is a deliberate word-split option list
      BODY="$(cexec curl -s --max-time 10 $TLS_OPTS -H "apikey: $APIKEY" "$CORE_URL/file/$DATA_ID")"
      case "$BODY" in
        *'"progress_percentage": 100'*|*'"progress_percentage":100'*)
          VERDICT="$(echo "$BODY" | sed -n 's/.*"scan_all_result_a"[: ]*"\([^"]*\)".*/\1/p')"
          ok "scan completed through the mesh, verdict: ${VERDICT:-unknown}"
          scanned=1; break ;;
      esac
      sleep 2
    done
    # Falling out of the loop is a FAILURE, not silence: a stalled scan or 45 failed
    # polls would otherwise let the script exit 0.
    [ "$scanned" -eq 1 ] || no "scan did not reach 100% in 90s (polling exhausted)"
  fi
fi

cleanup_client
trap - EXIT

echo
echo "===================================="
echo " pass=$pass  fail=$fail  skip=$skip"
echo "===================================="
[ "$fail" -eq 0 ]
