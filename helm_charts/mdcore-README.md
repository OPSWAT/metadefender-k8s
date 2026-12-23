
Metadefender core
===========

This is a Helm chart for deploying MetaDefender Core (https://docs.opswat.com/mdcore/kubernetes-configuration) in a Kubernetes cluster

This chart can deploy the following depending on the provided values:
- One or more MD Core instances 
- A PostgreSQL database instance pre-configured to be used by MD Core

In addition to the chart, we also provide a number of values files for specific scenarios:
- `mdcore-aws-eks-values.yml` - for deploying in an AWS environment using Amazon EKS
- `mdcore-azure-aks-values.yml` - for deploying in an Azure environment using AKS
- `mdcore-azure-gcloud-*.yml` - for deploying in an GCP environment using GKE
- `mdcore-openshift.yml` - for deploying in an OpenShift environment

## Installation

### From source
MD Core can be installed directly from the source code, here's an example using the generic values:
```console
git clone https://github.com/OPSWAT/metadefender-k8s.git metadefender
cd metadefender/helm_carts
helm install my_mdcore ./mdcore
```

### From the GitHub helm repo
The installation can also be done using the helm repo which is updated on each release:
 ```console
helm repo add mdk8s https://opswat.github.io/metadefender-k8s/
helm repo update mdk8s
helm install my_mdcore mdk8s/metadefender_core
```

### OpenShift deployment

`mdcore-openshift.yml` is a **reference configuration** for deploying MD Core on Red Hat OpenShift under the platform's default security standards. It deploys MD Core and PostgreSQL as **non-root containers under the `restricted-v2` SCC**, declares their security context explicitly, and exposes MD Core through an OpenShift **Route** with TLS. The license key is the only value you have to supply.

`restricted-v2` is the SCC OpenShift applies to authenticated users' workloads by default. It denies all host access, requires a UID and SELinux context allocated to the namespace, requires all Linux capabilities to be dropped, and disallows privilege escalation. Three consequences affect this chart:

- The pod runs as an **arbitrary, per-namespace UID** which has **no entry in the container's user database** and **cannot write to the container's root directory**.
- **`hostPath` volumes are not permitted**, so the chart's default `storage_provisioner: hostPath` cannot be used.
- All **capabilities must be dropped** and privilege escalation disallowed.

#### **Security context**

The reference configuration declares the security posture on the pod, on both application containers, and on the init container, rather than letting the SCC mutate the pod silently at admission time. That makes the manifests reviewable, lets them be checked by a policy engine, and lets them run unchanged on a plain Kubernetes cluster whose namespaces use Pod Security Admission in `restricted` mode.

| Setting | Value | Purpose |
| ------- | ----- | ------- |
| `runAsNonRoot` | `true` | never run as UID 0 |
| `allowPrivilegeEscalation` | `false` | block setuid/setgid escalation |
| `capabilities.drop` | `[ALL]` | drop every Linux capability |
| `seccompProfile.type` | `RuntimeDefault` | apply the runtime's default seccomp filter |

`runAsUser`, `runAsGroup` and `fsGroup` are deliberately **not** set. OpenShift allocates a UID range and an SELinux context per namespace and injects them; hardcoding a UID would be rejected by the SCC. MD Core and PostgreSQL both run correctly under whatever UID the namespace assigns.

`readOnlyRootFilesystem` is **not** enabled: MD Core writes to several paths inside its install directory at runtime, so a read-only root filesystem would require mounting a writable volume over each of them.

#### **ConfigMap and Secret configuration**

The chart creates these itself; no manual step is required. Credentials are never placed in the pod spec — they are referenced from Secrets via `secretKeyRef`.

| Object | Kind | Contents |
| ------ | ---- | -------- |
| `mdcore-env` | ConfigMap | database host/port/mode, REST port, `STORAGE_PATH`, activation server |
| `<release>-config` | ConfigMap | the `env` values (health check, proxy, Splunk, licensing settings) |
| `mdcore-cred` | Secret | MD Core web interface user and password |
| `mdcore-postgres-cred` | Secret | PostgreSQL user and password |
| `mdcore-api-key` | Secret | MD Core REST API key |
| `mdcore-license-key` | Secret | MD Core license key |

Any credential left unset is generated randomly on first install. Secrets are intentionally **retained when the chart is uninstalled** so a reinstall reuses the same credentials — delete them explicitly, or delete the namespace, if you want them gone.

#### **Cluster requirements**
No image pull secret and no StorageClass are required for a default deployment — `mdcore-openshift.yml` deploys the upstream `postgres:18` image with an ephemeral database, which works on any OpenShift cluster. You only need a valid MD Core license key.

Optional, depending on how you deploy:
- **Database persistence**: an existing StorageClass, if you uncomment the `pvc` block in `mdcore-openshift.yml`. Check what is available with `oc get storageclass`. For production, prefer an external managed PostgreSQL service (`deploy_with_core_db: false`) over an in-cluster database.
- **A RedHat PostgreSQL image**: only if you specifically want RedHat-supported images instead of the upstream one. Those images live in `registry.redhat.io` and need a pull secret, and they expect `POSTGRESQL_*` environment variables rather than the `POSTGRES_*` ones the chart sets by default:
```
oc create secret docker-registry imagepullsecret --docker-server=registry.redhat.io --docker-username=<REDHAT_USER> --docker-password=<REDHAT_PASSWORD> --docker-email=<REDHAT_EMAIL>

oc secrets link <OPENSHIFT_USER> imagepullsecret --for=pull
```

#### **Helm chart**
To deploy the helm chart directly in a RedHat OpenShift cluster we have the `mdcore-openshift.yml` values file. It differs from the generic values in the following ways:
- **Security context**: declared explicitly on the pod and on every container, as described above.
- **Service exposure**: an OpenShift Route with edge TLS, instead of an Ingress. See the section below.
- **Database readiness check**: the init container is overridden to call `pg_isready` with an explicit `-U $DB_USER`. Without it, libpq derives the default database user from the current UID; that lookup fails for the arbitrary UID, so `pg_isready` exits 3 (`no attempt`) without ever connecting and the pod stays in `Init:0/1` indefinitely. Keep the image tag in that override in sync with `core_components.md-core.image` when upgrading.
- **Writable `STORAGE_PATH`**: an `emptyDir` is mounted at `/metadefendercore`. The MD Core entrypoint creates this directory at the container's root, which the arbitrary UID cannot write — without the mount the container exits with `Cannot create '/metadefendercore' directory.` and crash-loops. Replace the `emptyDir` with a PVC if sanitized / DLP-processed / quarantined files must be retained.
- **Storage**: no `hostPath` and no PVC by default. Neither component declares a `persistentDir`, so both use ephemeral container storage. **The in-cluster database does not survive a pod restart** — see the notes in the values file for the persistent and external-database options.
- **PostgreSQL image**: the chart default (`postgres:18`) is kept. It runs correctly under `restricted-v2` as long as its data directory is not a mounted volume.
- **Liveness probe**: `initialDelaySeconds` is raised to 600. On first boot MD Core downloads all engine definitions, which can exceed the default 90s and cause the pod to be killed mid-download.
- **Ingress**: disabled, since a Route is the usual way to expose a service on OpenShift (see below).

Example installation when using local helm files and setting the custom values manually:
```
helm install my_mdcore ./helm_charts/mdcore -f mdcore-openshift.yml \
 --set 'mdcore_license_key=<SET_LICENSE_KEY>'
```

#### **Exposing MD Core**

The chart can create the OpenShift Route for you, so no manual step in the console is needed. It is rendered from `templates/exposure/route.yaml` when `exposure.mode` is `route`, using the `core_route` block. `core_route` is absent from the chart's default values and the default mode is `none`, so nothing is created on non-OpenShift clusters and the Route API does not need to exist there. `mdcore-openshift.yml` enables it:

```yaml
exposure:
  mode: route
core_route:
  service: md-core
  port: 8008
  host: ""                             # empty -> OpenShift generates the hostname
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
```

With `host` left empty, OpenShift generates `<route-name>-<namespace>.apps.<cluster-domain>`, which keeps this file portable across clusters. Set `host` for a fixed hostname; the `<APP_NAMESPACE>` placeholder is replaced with the release namespace.

TLS terminates at the router (`edge`) and plain HTTP is redirected to HTTPS, so the REST API and web UI are not served unencrypted outside the cluster. The router's default certificate is used. To serve your own certificate, add `certificate` and `key` under `tls`. For encryption all the way to the pod, configure MD Core's own TLS (`core_components.md-core.tls`) and change `termination` to `reencrypt`.

Check the assigned hostname after installation with:
```
oc get route core-route
```

To expose MD Core some other way instead, leave `exposure.mode` at `none` and use a `LoadBalancer`/`NodePort` service (`core_components.md-core.service_type`), or select the chart's Ingress or Gateway API with `exposure.mode` (below).

### Exposure

Nothing is exposed by default: the chart only creates the `md-core` Service (`core_components.md-core.service_type`: `ClusterIP`, `NodePort`, `LoadBalancer` or `Headless`). Set `exposure.mode` to have the chart create more:

| `exposure.mode` | Behaviour |
|-----------------|-----------|
| `none` (default) | No Ingress and no Gateway API objects, Service only |
| `ingress` | Creates a Kubernetes Ingress. Configure it with the optional `core_ingress` block (`host`, `class`, `ingress_annotations`, `tls`, ...), which is not in the default values: see `mdcore-ingress-contour-values.yml` (Envoy-based Contour controller) and the cloud values files (AWS ALB, GCE, AGIC). Without the block the Ingress uses host `<APP_NAMESPACE>-mdcore.k8s`, service `md-core` and port 8008. |
| `gateway` | Creates Gateway API objects for Envoy Gateway: a `Gateway` (dedicated mode), an `HTTPRoute` to `md-core:8008`, and a `ClientTrafficPolicy` that allows underscore headers |
| `route` | Creates an OpenShift Route from the `core_route` block |

```console
helm install mdcore ./mdcore -f mdcore-ingress-contour-values.yml
helm install mdcore ./mdcore --set exposure.mode=gateway --set 'exposure.defaults.hostnames={mdcore.example.com}'
```

Envoy appears in two ways: `exposure.mode: gateway` uses Envoy Gateway through the Gateway API (`mdcore-gateway-envoy-values.yml`), while `exposure.mode: ingress` with the Contour controller uses Envoy through the Ingress resource (`mdcore-ingress-contour-values.yml`). Envoy Gateway itself does not serve Ingress.

**Prerequisites for `mode: gateway`:** install the Gateway API CRDs and Envoy Gateway (GatewayClass `eg`) in the cluster; this chart does **not** install them, and `helm install` fails if the CRDs are missing. Set `exposure.defaults.hostnames`, the default is a placeholder. TLS is off by default.

**Shared vs dedicated Gateway:**

```yaml
# Dedicated (default) - chart creates Gateway + HTTPRoute
exposure:
  mode: gateway
  gateway:
    mode: dedicated
    className: eg
  defaults:
    hostnames:
      - <APP_NAMESPACE>-mdcore.k8s
    tls:
      mode: Terminate          # None | Terminate | providerManaged
      secret: mdcore-tls

# Shared - HTTPRoute only, attach to an existing Gateway
exposure:
  mode: gateway
  gateway:
    mode: shared
    gatewayName: shared-gateway
  defaults:
    hostnames:
      - <APP_NAMESPACE>-mdcore.k8s
```

**`tls.mode` values** (dedicated mode only - in shared mode the Gateway, and therefore its TLS, belongs to whoever owns that Gateway):

| `tls.mode` | Listeners rendered | Certificate comes from |
| --- | --- | --- |
| `None` (default) | HTTP `:80` | - |
| `Terminate` | HTTP `:80` + HTTPS `:443` | `tls.secret` (a `kubernetes.io/tls` Secret you create) |
| `providerManaged` | HTTP `:80` + HTTPS `:443` | the Gateway implementation, named by `tls.options` |

`Passthrough` is **rejected by the chart**. A Passthrough listener hands raw TLS to the backend, which only a `TLSRoute` can route - that type is in the Gateway API *experimental* channel and this chart renders an `HTTPRoute` - and MD Core serves plain HTTP on `8008`, so it cannot terminate TLS itself.

`tls.mode: providerManaged` requires a non-empty `tls.options` (a GKE *global* certificate map is not a listener option - see the GKE tab), because the Gateway API rejects a `Terminate` listener that carries neither `certificateRefs` nor `options`:

```yaml
exposure:
  defaults:
    tls:
      mode: providerManaged
      options:
        networking.gke.io/cert-manager-certs: mdcore-cert   # GKE regional Gateway: Certificate Manager certificate(s)
```

Turning on HTTPS does **not** turn off HTTP: the `:80` listener is always rendered, so redirect or block it at the Gateway if plaintext is unacceptable.

For a TLS Secret in another namespace, the Gateway owner must apply a `ReferenceGrant` in that Secret's namespace (see the Gateway API docs); this chart does not create cross-namespace grants.

**Upgrading from a release that used `core_ingress.enabled` / `core_route.enabled`:** those flags are gone. Set `exposure.mode: ingress` (or `route`) instead.

**Deprecation:** Ingress remains supported with **no removal date in chart 5.22 / Core 5.24**. OpenShift Route is not retired. Recipes for other Gateway API implementations (NGINX Gateway Fabric, Istio, AWS, Azure, GKE) are provided separately.

**Envoy Gateway:** GatewayClass name is typically `eg`. Shared mode attaches an `HTTPRoute` to an existing Gateway; dedicated mode sets `exposure.gateway.className: eg` so the chart creates the Gateway. Optional EnvoyProxy config goes through `exposure.gateway.infrastructure.parametersRef`. Session persistence is not a portable chart key — emit a `BackendTrafficPolicy` (or similar) via `exposure.extraPolicies`. See `mdcore-gateway-envoy-values.yml`.

> **Required for the web UI behind Envoy Gateway.** Envoy rejects any request whose header
> names contain underscores (`headers_with_underscores_action` defaults to `RejectRequest`),
> and the MD Core login API takes the `need_session_cookie` header — so `POST /login` is
> answered with **400 at the proxy** and the UI cannot log in. The REST API is unaffected
> unless a client sends underscore headers. The dashed spelling is accepted by Envoy but
> ignored by MD Core, so renaming is not a workaround. `mdcore-gateway-envoy-values.yml`
> ships the fix in `exposure.extraPolicies`:
>
> ```yaml
> exposure:
>   extraPolicies:
>     - apiVersion: gateway.envoyproxy.io/v1alpha1
>       kind: ClientTrafficPolicy
>       metadata:
>         name: mdcore-allow-underscore-headers
>       spec:
>         targetRefs:
>           - group: gateway.networking.k8s.io
>             kind: Gateway
>             name: eg-gateway     # must match your Gateway's name
>         headers:
>           withUnderscoresAction: Allow
> ```

Two prerequisites that are easy to miss with Envoy Gateway:

- **The extension CRDs are separate.** `ClientTrafficPolicy`, `BackendTrafficPolicy`, `EnvoyProxy` and friends are **not** part of the upstream Gateway API CRD set. If only the upstream CRDs are installed, apply the Envoy Gateway ones from the `gateway-helm` chart's `crds/generated/` directory (they are all in the `gateway.envoyproxy.io` group, so the upstream Gateway API CRDs are untouched).
- **Restart the controller after installing them.** `envoy-gateway` does not watch CRD types that did not exist when it started, so a policy created before the restart is accepted but silently has no effect — it appears simply to be ignored. `kubectl rollout restart deployment/envoy-gateway -n envoy-gateway-system`.

**Browser login needs TLS.** MD Core issues its session cookie with the `Secure` attribute, and browsers refuse to store a `Secure` cookie over plain `http://`. An HTTP-only listener (`tls.mode: None`, the shared example's default) is fine for REST clients but will not complete a web-UI login — use `tls.mode: Terminate` with an HTTPS listener on the Gateway for that.

**NGINX Gateway Fabric:** see `mdcore-gateway-nginx-values.yml` (shared Gateway; GatewayClass depends on your NGF install). The chart's default `extraPolicies` is an Envoy `ClientTrafficPolicy`, which NGF cannot serve — the recipe replaces it with the NGF equivalent rather than clearing it.

> **Required for the web UI behind NGF.** NGINX **silently drops** any request header whose
> name contains underscores (`underscores_in_headers` defaults to `off`), and the MD Core
> login API takes the `need_session_cookie` header — so `POST /login` never receives it and
> the UI cannot log in. Unlike Envoy, which answers 400 at the proxy, nothing is rejected:
> the request reaches MD Core with the header missing. The REST API is unaffected unless a
> client sends underscore headers, and the dashed spelling is ignored by MD Core, so renaming
> is not a workaround. `mdcore-gateway-nginx-values.yml` ships the fix in
> `exposure.extraPolicies`:
>
> ```yaml
> exposure:
>   extraPolicies:
>     - apiVersion: gateway.nginx.org/v1alpha1
>       kind: SnippetsPolicy
>       metadata:
>         name: mdcore-allow-underscore-headers
>       spec:
>         targetRefs:
>           - group: gateway.networking.k8s.io
>             kind: Gateway
>             name: nginx-gateway     # must match your Gateway's name
>         snippets:
>           - context: http.server
>             value: "underscores_in_headers on;"
> ```

Three prerequisites that are easy to miss with NGF:

- **Snippets are off by default.** `SnippetsPolicy` and `SnippetsFilter` are only registered when NGF is installed with `--set nginxGateway.snippets.enable=true` (or `--snippets` on the `nginx-gateway` container plus the matching RBAC rules). Without it the CRD is absent and `helm install` fails with `no matches for kind "SnippetsPolicy"`.
- **The policy must share the Gateway's namespace.** `SnippetsPolicy` only attaches to Gateways in its own namespace, and the chart renders `extraPolicies` into the release namespace. If the Gateway lives elsewhere (`exposure.gateway.gatewayNamespace`), apply the policy in that namespace by hand instead of through `extraPolicies`.
- **NGF does not validate snippet contents.** A bad directive makes NGF roll back to the last valid configuration instead of surfacing an error on the resource, so confirm with `kubectl logs` on the `nginx-gateway` pod after applying.

**Istio:** see `mdcore-gateway-istio-values.yml` (shared Gateway; GatewayClass `istio`). The chart's default `extraPolicies` is an Envoy Gateway `ClientTrafficPolicy`, which Istio does not serve — the recipe **clears** it (`extraPolicies: []`). Leaving it set makes `helm install` fail with `no matches for kind "ClientTrafficPolicy"`.

Install the prerequisites with the `helm` CLI; Istio's Gateway API support is built into istiod and needs no extra component:

```
kubectl apply -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml"
helm install istio-base istio/base   --version 1.30.8 -n istio-system --create-namespace
helm install istiod     istio/istiod --version 1.30.8 -n istio-system --wait
```

Creating a `Gateway` with `gatewayClassName: istio` makes istiod deploy the data plane for it automatically (a `<gateway-name>-istio` Deployment and Service in the Gateway's namespace) — there is no separate controller install as with NGF.

> **No underscore-header workaround is needed with Istio.** This is the one implementation of
> the three where the MD Core web UI works through the Gateway untouched. Istio's data plane is
> Envoy, but Istio leaves `headers_with_underscores_action` at Envoy's `ALLOW` default instead
> of overriding it to `RejectRequest` the way Envoy Gateway does, so the `need_session_cookie`
> login header reaches MD Core unchanged and `POST /login` returns its `Set-Cookie`. Verified
> end to end on 2026-11-12 (Istio 1.30.8, Gateway API v1.6.3, MD Core 5.24.0): the cookie was
> present through the Gateway and absent only in the no-header control.

Two Istio-specific notes:

- **Session stickiness is not a Gateway API field here.** Istio does not implement the Gateway API session-persistence fields, so emit a `networking.istio.io/v1` `DestinationRule` against the backing Service (a commented example is in the recipe) rather than expecting a portable chart key.
- **`Programmed=False` with `AddressNotAssigned` is a load-balancer problem, not an Istio one.** On a cluster with no LoadBalancer allocator (plain minikube, kind) the generated Service stays `<pending>` and the Gateway never reports `Programmed`, although routing already works via the NodePort. Run `minikube tunnel`, or install MetalLB, to get an address assigned.

**AWS (ALB / AWS Load Balancer Controller):** see `mdcore-gateway-aws-values.yml` (dedicated Gateway; GatewayClass bound to `gateway.k8s.aws/alb`, conventionally named `alb`). The chart's default `extraPolicies` is an Envoy Gateway `ClientTrafficPolicy`, which ALBC does not serve — the recipe **clears** it (`extraPolicies: []`). No underscore-header workaround is needed: the ALB forwards `need_session_cookie` unchanged.

Validated on EKS **1.37** with ALBC v3.6.3, Gateway API CRDs v1.6.3 and MD Core 5.24.0 — MD Core served through an ALB with no Ingress object present, re-verified end to end after an in-place control-plane upgrade from 1.34 through 1.37 (Gateway, HTTPRoute, GatewayClass and the ALB all survived unchanged).

The underscore-header behaviour was measured, not assumed: `POST /login` through the ALB with the `need_session_cookie` header returns `Set-Cookie: session_id_ometascan=…; Secure; HttpOnly; SameSite=Lax`, and the same request without the header returns no cookie. The ALB passes the header through untouched.

**Gap: the two ALB Ingress annotations have no portable Gateway API field.** On ALBC they are typed CRD fields rather than annotations, so there is nothing for a chart key to map onto:

| Ingress annotation (`exposure.mode: ingress`) | ALBC Gateway API equivalent |
| --- | --- |
| `alb.ingress.kubernetes.io/scheme` | `LoadBalancerConfiguration.spec.scheme` |
| `alb.ingress.kubernetes.io/target-type` | `TargetGroupConfiguration.spec.defaultConfiguration.targetType` |

Both are reached through `Gateway.spec.infrastructure.parametersRef` — group `gateway.k8s.aws`, served at `v1` and `v1beta1`, namespaced. **The chart deliberately exposes no portable keys for these**, and none are planned: a `scheme:` or `targetType:` key in `values.yaml` would be meaningful on exactly one implementation. Use the existing `exposure.gateway.infrastructure.parametersRef` escape hatch, which is rendered only on a Gateway the chart owns (`gateway.mode: dedicated`):

```yaml
exposure:
  mode: gateway
  gateway:
    mode: dedicated
    className: alb
    infrastructure:
      parametersRef:
        group: gateway.k8s.aws
        kind: LoadBalancerConfiguration
        name: mdcore-alb      # must be in the same namespace as the Gateway
```

> **Every item below produces a setup that looks healthy and simply does not route** — no pod error,
> no event, no Helm failure. They are the difference between a working ALB and an hour of staring
> at a provisioned load balancer that answers nothing.
>
> 1. **The Gateway API controllers are off unless the CRDs were there first.** ALBC decides at
>    startup whether to run them, and the `ALBGatewayAPI` / `NLBGatewayAPI` gates were observed off
>    on a v3.6.3 install. Installed before the `gateway.k8s.aws` CRDs exist, the controller comes up
>    healthy and ignores every Gateway and HTTPRoute. Apply the CRDs first and set the gate
>    explicitly: `--set controllerConfig.featureGates.ALBGatewayAPI=true`.
> 2. **The ALBC Helm chart ships zero CRDs.** `helm template --include-crds` emits none. The
>    `gateway.k8s.aws` types are a separate apply from
>    `config/crd/gateway/gateway-crds.yaml` in the controller repository, on top of the upstream
>    Gateway API standard channel.
> 3. **A `TargetGroupConfiguration` carries `spec.targetReference` *or* is referenced as a
>    `defaultTargetGroupConfiguration` — never both.** The validated recipe uses the first shape,
>    pointing at the `md-core` Service. Getting it wrong leaves the Gateway at
>    `Accepted=False (Invalid)`, visible *only* in `.status.conditions`. It looks exactly like an ALB
>    that is slow to come up.
> 4. **`targetType: ip` is required, not a preference.** ALBC infers `instance`, which needs a
>    NodePort Service — but in gateway mode `md-core` is ClusterIP. Left at the default, the ALB
>    provisions with no targets.
> 5. **`extraPolicies: []` is mandatory.** `gateway.envoyproxy.io` does not exist on an ALBC cluster,
>    so the chart's Envoy default fails the render outright with
>    `no matches for kind "ClientTrafficPolicy"`.
> 6. **Subnet discovery needs tags.** ALBC looks for `kubernetes.io/role/elb`. On an account where
>    those tags are missing or shared, name the subnets explicitly with
>    `LoadBalancerConfiguration.spec.loadBalancerSubnets` instead of tagging them.
> 7. **The first request through a freshly programmed Gateway fails.** The ALB's DNS name resolves
>    before its listener accepts connections, so attempt 1 is a connection refused (curl exit 7,
>    `000`) and attempt 2 succeeds. Same warm-up requirement as the other implementations, different
>    cause — retry before concluding anything is wrong.

**TLS on ALBC works, but only with an ACM certificate — the chart's `tls.secret` is ignored.** ALBC never reads `certificateRefs`; it resolves the certificate by **ACM discovery from the route hostname**. You therefore cannot bring your own Kubernetes TLS Secret through this chart on ALBC, but HTTPS itself is fully supported.

Verified end to end on the live cluster: with an ACM certificate whose domain matched the hostname, ALBC created the HTTPS `:443` listener and attached the discovered certificate automatically (`Gateway Accepted=True`), and MD Core served `/readyz`, `/stat/engines` (18/18 active) and the web UI over HTTPS. `POST /login` returned its `Secure` session cookie over HTTP/2 — so the **web UI is usable on an ALB**, which it is not over plain HTTP.

To turn it on:

1. Put a certificate in ACM whose domain matches the hostname you are going to serve — import your own, or request one for a domain you control.
2. Set `exposure.defaults.hostnames` to that exact hostname.
3. Set `exposure.defaults.tls.mode: Terminate`. `tls.secret` is required by the Gateway API schema but has no effect here.

**With no matching ACM certificate the Gateway is rejected**, and the failure is easy to misread:

| Chart config | Gateway `Accepted` | Controller error |
| --- | --- | --- |
| `tls.mode: Terminate`, `hostnames: []` | `False (Invalid)` | `No hostnames found for TLS cert discovery for listener … with protocol:port HTTPS:443` |
| `tls.mode: Terminate`, hostname with no ACM cert | `False (Invalid)` | `no certificate found for host: <hostname>` |

Three things to know about that failure:

- **The condition hides the reason.** `Accepted=False` carries only `Check Gateway Events for more information.` The real message is in the Gateway's events (`FailedBuildModel`) and the controller log — nowhere else.
- **It is invisible from outside.** While `Accepted=False` the ALB keeps serving the *last good model*: `/readyz` stayed `200` throughout and no `:443` listener was ever created. A rejected TLS change looks exactly like a working deployment that has quietly stopped reconciling.
- **Recovery is clean.** Reverting to `tls.mode: None` returns the Gateway to `Accepted=True` with no manual cleanup.

A certificate can also be named explicitly in `LoadBalancerConfiguration.spec.listenerConfigurations[].defaultCertificate` rather than discovered by hostname.

`tls.mode: providerManaged` is a separate story: it rendered a Gateway the API server rejected in 5.24.0, and from 5.24.2 it renders correctly once `tls.options` is set. That does **not** make it the ALBC path, because ALBC selects certificates by matching ACM against the hostname rather than from listener options. It was not validated on ALBC — use `Terminate` with an ACM certificate.

Left at `tls.mode: None` the ALB serves plain HTTP: fine for REST clients, but the `Secure` session cookie means a browser will not complete a web-UI login.

Two more ALBC notes:

- **The HTTPRoute hostname becomes a Host-header match** in the ALB listener rule. Point a CNAME at the ALB's DNS name, or the request must carry that Host header — hitting the ALB's own name with the recipe's placeholder hostname returns 404 from the ALB, not from MD Core.
- **Session stickiness is a target-group attribute**, not a Gateway API field: `stickiness.enabled` under `TargetGroupConfiguration.spec.defaultConfiguration.targetGroupAttributes`.

**Azure (Application Gateway for Containers):** see `mdcore-gateway-azure-values.yml` (dedicated Gateway; GatewayClass `azure-alb-external`, or `azure-alb-internal` for a private frontend). The chart's default `extraPolicies` is an Envoy Gateway `ClientTrafficPolicy`, which AKS cannot serve — the recipe **clears** it (`extraPolicies: []`). Leaving it set makes `helm install` fail with `no matches for kind "ClientTrafficPolicy"`.

**Azure has two L7 products and only one speaks Gateway API.** Application Gateway for Containers (AGC) is Gateway API native. Application Gateway driven by AGIC (`appgw.ingress.kubernetes.io/*` annotations) is **Ingress only** — AGIC does not implement the Gateway API at all, so there is no migration for it: keep `exposure.mode: ingress`.

Mapping from the Ingress/Service path used by `mdcore-azure-aks-values.yml`:

| Today (`exposure.mode: ingress` / Service) | AGC Gateway API equivalent |
| --- | --- |
| `service.beta.kubernetes.io/azure-load-balancer-internal: "true"` | `exposure.gateway.className: azure-alb-internal` (private frontend, reached through approved private endpoints) |
| `sessionAffinity: ClientIP` on the Service | `BackendLoadBalancingPolicy` via `exposure.extraPolicies` — not a portable chart key, and the Service-level setting does not apply because AGC sends traffic straight to pods |
| `appgw.ingress.kubernetes.io/*` (AGIC) | **none** — AGIC does not implement Gateway API |
| TLS certificate | `tls.mode: Terminate` + `tls.secret`, a `kubernetes.io/tls` Secret (Key Vault via the Secrets Store CSI driver is unsupported by AGC) |

**Install ALB Controller as the AKS add-on, not with Helm.** The Helm path makes *you* create a managed identity and three role assignments; that needs Owner or User Access Administrator, and a plain **Contributor cannot do it** (`Microsoft.Authorization/*/Write` is in Contributor's NotActions). The add-on has the AKS resource provider create the identity, its federated credential, the role assignments and the delegated `aks-appgateway` subnet instead:

```
az aks create -g <RG> -n <CLUSTER> \
  --network-plugin azure --network-plugin-mode overlay \
  --enable-oidc-issuer --enable-workload-identity \
  --enable-gateway-api --enable-application-load-balancer
```

Both add-on features are in preview and need `ApplicationLoadBalancerPreview` and `ManagedGatewayAPIPreview` registered first. **Do not apply the upstream Gateway API CRDs by hand** — `--enable-gateway-api` installs an AKS-managed Gateway API and a manual `standard-install.yaml` apply collides with it. This is the inverse of the Envoy Gateway and NGF recipes.

The chart does not create the `ApplicationLoadBalancer` custom resource; AGC has no Gateway until one exists. See the recipe for the manifest.

> **No underscore-header workaround is needed with AGC**, the same as Istio. AGC forwards the
> `need_session_cookie` login header unchanged, so `POST /login` returns its `Set-Cookie` and the
> web UI works through the Gateway untouched. Verified on 2026-11-17 (AKS 1.36.5, ALB Controller
> add-on, MD Core 5.24.0) with a no-header control: the cookie was present only when the header
> was sent. Browser login still needs TLS — the cookie carries `Secure`.

Three Azure-specific notes:

- **Bind the Gateway with `exposure.gateway.annotations` (chart 5.24.2+), not `infrastructure`.** AGC attaches a Gateway to its AGC resource through `Gateway.metadata.annotations` (`alb.networking.azure.io/alb-name` and `alb-namespace`, or `alb-id` for a bring-your-own deployment). ALB Controller never reads `spec.infrastructure`, so a Gateway configured there is accepted and then silently ignored. A bring-your-own frontend is named through `exposure.gateway.addresses`.
- **`tls.mode: providerManaged` is not supported, and fails invisibly.** The listener reports `Accepted=True` but `Programmed=False` with an opaque *"failed to process request; try again or create a support case"*, and it takes the whole Gateway down with it — the working `http` listener drops to `Programmed=False` too. Meanwhile AGC keeps serving the last good configuration, so `:80` and `:443` both keep returning 200 and a rejected change looks exactly like a working deployment. The only signal is `.status`. Use `Terminate`; reverting recovers both listeners with no cleanup.
- **Two readiness signals lie.** The `ApplicationLoadBalancer` CR reports `status: True` on its `Deployment` condition while `reason` is still `InProgress`, so `kubectl get applicationloadbalancer` prints `DEPLOYMENT True` minutes early — gate on `reason: Ready` (the slow part is the subnet association, ~5-7 min). And the Gateway's `status.addresses` is populated one reconcile *before* `Programmed=True`, so an assigned FQDN is not readiness. The frontend FQDN is only knowable after that, which is why the recipe ships `hostnames: []` — a hostname that does not match what the client sends returns 404.

**Google Cloud (GKE Gateway):** see `mdcore-gateway-gcloud-values.yml` (dedicated Gateway; GatewayClass `gke-l7-global-external-managed`). The chart's default `extraPolicies` is an Envoy Gateway `ClientTrafficPolicy`, which GKE does not serve — the recipe **clears** it (`extraPolicies: []`). Leaving it set makes `helm install` fail with `no matches for kind "ClientTrafficPolicy"`.

**There is no controller to install.** GKE's Gateway controller is part of the cluster; `--gateway-api=standard` turns it on and installs a **GKE-managed** copy of the upstream Gateway API CRDs. Do **not** apply `standard-install.yaml` by hand — it collides with the managed copy, the same as on AKS, and the inverse of the Envoy Gateway / NGF recipes.

```
gcloud container clusters create <CLUSTER> --zone <ZONE> \
  --release-channel regular --gateway-api=standard --enable-ip-alias --disk-size=200
# or on an existing cluster:
gcloud container clusters update <CLUSTER> --zone <ZONE> --gateway-api=standard
```

Validated on GKE **1.36.4-gke.2377000** (us-central1-a, Regular channel) with the GKE-managed Gateway API (bundle **v1.6.0**, standard channel) and MD Core 5.24.0 — **23/23** end-to-end checks with a dedicated Gateway, TLS terminated by the load balancer from a Kubernetes Secret, and an EICAR scan returning `Infected`, with no Ingress object present.

Mapping from the Ingress/Service path used by the `mdcore-gcloud-*` recipes:

| Today (`exposure.mode: ingress` / Service) | GKE Gateway equivalent |
| --- | --- |
| `core_ingress.class: gce` | `exposure.gateway.className: gke-l7-global-external-managed` |
| `kubernetes.io/ingress.class: gce-internal` | `exposure.gateway.className: gke-l7-rilb` (+ a proxy-only subnet) |
| `kubernetes.io/ingress.global-static-ip-name` | `exposure.gateway.addresses: [{type: NamedAddress, value: <name>}]` — the Ingress-era `networking.gke.io/addresses` annotation is ignored by the Gateway controller |
| `networking.gke.io/managed-certificates` + `ManagedCertificate` CRD | **none** — not supported by the Gateway controller. Use a TLS Secret, or Certificate Manager (see below) |
| `service_type: LoadBalancer` on `md-core` | `ClusterIP` — the load balancer reaches Pods through a NEG, so an L4 Service LB is redundant |
| `BackendConfig` health check | `HealthCheckPolicy` (`networking.gke.io/v1`) via `exposure.extraPolicies` — not needed by default, see below |
| `sessionAffinity: ClientIP` on the Service | `GCPBackendPolicy` via `exposure.extraPolicies` — not a portable chart key, and the Service setting does not apply because traffic goes straight to Pods |

**Choosing the class** — internal vs external is the GatewayClass here, not an annotation:

| GatewayClass | Load balancer | Proxy-only subnet |
| --- | --- | --- |
| `gke-l7-global-external-managed` | global external Application LB (anycast VIP) | no |
| `gke-l7-regional-external-managed` | regional external Application LB | **yes** |
| `gke-l7-rilb` | regional **internal** Application LB | **yes** |
| `gke-l7-gxlb` | global external, classic | no |

> **Three things that fail with no Gateway error at all.**
>
> 1. **`md-core` stays `Pending` on default-sized nodes.** MD Core requests 60Gi of
>    `ephemeral-storage` and GKE reserves over half the boot disk: on `e2-standard-8`/`pd-balanced`
>    a 100 GB node offers only **~43.8 GiB** allocatable, a 200 GB node **~97.4 GiB**. The symptom is
>    `0/2 nodes are available: 2 Insufficient ephemeral-storage`, while the Gateway programs
>    happily with no healthy backend. Create nodes with `--disk-size=200`.
> 2. **GatewayClasses appear minutes after the cluster is `RUNNING`.** On a fresh cluster
>    `kubectl get gatewayclass` printed `No resources found` for roughly four minutes. A Gateway
>    applied in that window is never reconciled. Wait for the four classes before installing.
> 3. **`Programmed=True` is not "serving".** See the readiness note below.

**TLS: `tls.mode: Terminate` with your own Kubernetes Secret works, and is the validated path.** Create the Secret and point the chart at it; the load balancer served exactly that certificate, and MD Core answered `/readyz`, `/stat/engines` (18/18 production) and the web UI over HTTPS, with `POST /login` returning its `Secure; HttpOnly; SameSite=Lax` cookie over HTTP/2 — so the **browser UI is usable**, which it is not over plain HTTP.

**Certificate Manager binds in two different places depending on the Gateway's scope**, and this is the easiest thing on GKE to get wrong:

| Scope | Where the certificate is named | Chart key |
| --- | --- | --- |
| **Global** (`gke-l7-global-external-managed`, `gke-l7-gxlb`) | `Gateway.metadata.annotations` → `networking.gke.io/certmap` | `exposure.gateway.annotations` (chart 5.24.2+) |
| **Regional** (`gke-l7-regional-external-managed`, `gke-l7-rilb`) | listener `tls.options` → `networking.gke.io/cert-manager-certs` | `tls.mode: providerManaged` + `tls.options` |

Note the regional key is `cert-manager-certs` and takes **certificates**, not a certificate **map**. GKE rejects a Gateway that carries the `certmap` annotation *and* `tls.certificateRefs`.

Both placements were tested on the live cluster and GKE distinguishes them explicitly:

| Placement | GKE's response |
| --- | --- |
| `certmap` in `tls.options` | `Error GWCER105: Listener "https" is invalid, err: invalid TLS option key "networking.gke.io/certmap"` — refused |
| `certmap` in `metadata.annotations` | GKE resolves it: `EXTERNAL_RESOURCE_NOT_FOUND: ... certificateMaps/<map> ... was not found` — the annotation is read and acted on |

Two things about that failure mode:

- **A refused certificate change looks like a working deployment.** While `GWCER105` was being emitted, `.status.conditions` still reported `Programmed=True` from the last good model and the load balancer kept serving the previous certificate. The `Warning` event on the Gateway is the only signal — `kubectl describe gateway`, not `kubectl get gateway`.
- **Recovery is clean.** Reverting to `tls.mode: Terminate` restored both listeners in about 100 seconds with no manual cleanup. While a bad change is pending, `Programmed` flips between `False` and absent.

> **Gap — Certificate Manager on a *global* Gateway needs a listener with no certificate fields.**
> Google's own global example carries the `certmap` annotation and an HTTPS listener with neither
> `certificateRefs` nor `options`. The chart cannot render that today: `Terminate` always emits
> `certificateRefs`, and `providerManaged` requires a non-empty `tls.options`. Setting the
> annotation together with `Terminate` does reach the certificate map (the error above proves GKE
> reads it), but it also leaves `certificateRefs` on the listener, which Google documents as
> invalid. **Use a TLS Secret on a global Gateway, or use Certificate Manager on a regional
> Gateway via `providerManaged`.** A fully validated global certmap path needs a chart change (a
> TLS mode that renders an HTTPS listener with no certificate fields) and a Certificate Manager
> map, which the validation project had no permission to create.

> **No underscore-header workaround is needed on GKE**, the same as Istio and Azure AGC. The
> Google Cloud load balancer forwards the `need_session_cookie` login header unchanged, so
> `POST /login` returns its `Set-Cookie` and the web UI works through the Gateway untouched.
> Measured with a no-header control: the cookie was present only when the header was sent.

Three more GKE notes:

- **Readiness: `Programmed=True` is necessary, not sufficient.** Adding the HTTPS listener to a live Gateway was measured going through two phases *after* the Gateway and both listeners reported `Programmed=True`: ~90s of connection failures (curl `000`), then ~80s of **HTTP 404**, then 200. The 404 phase looks exactly like an HTTPRoute hostname mismatch and is not one — retry for a few minutes. A freshly created HTTP listener was faster, answering 200 on the first attempt.
- **Status can describe the previous generation.** Right after `helm upgrade`, `.status.listeners[].conditions[].observedGeneration` still lagged `.metadata.generation`, so an immediate status read describes the old configuration. Compare the two before trusting it.
- **The NEG is automatic.** The GKE Gateway controller annotates the backing Service itself (`cloud.google.com/neg`) and creates the `ServiceNetworkEndpointGroup`; the recipe sets no NEG annotation. This requires a VPC-native (IP-alias) cluster.

**Documented gaps:** OpenShift router-generated hostname has no Gateway equivalent (keep Route); session stickiness under multi-replica / KEDA is implementation-specific (often `extraPolicies` or experimental Gateway API channel); the two ALB Ingress annotations (`scheme`, `target-type`) have no portable chart key and are set through typed `gateway.k8s.aws` CRDs (see the AWS part above); AGIC (classic Application Gateway) does not implement the Gateway API, so Ingress stays the only path for it; Certificate Manager on a *global* GKE Gateway needs an HTTPS listener carrying neither `certificateRefs` nor `options`, which the chart cannot render today (see the GKE part above), and GKE's Gateway controller does not support the `ManagedCertificate` CRD at all.

## Operational Notes
The entire deployment can be customized by overwriting the chart's default configuration values. Here are a few point to look out for when changing these values:
- Sensitive values (like credentials and keys) are saved in the Kubernetes cluster as secrets and are not deleted when the chart is removed and they can be reused for future deployments
- Credentials that are not explicitly set (passwords and the api key) and do not already exist as k8s secrets will be randomly generated, if they are set, the respective k8s secret will be updated or created if it doesn't exist
- **The license key value is mandatory**, if it's left unset or if it's invalid, the MD Core instance will report as "unhealthy" and it will be restarted
- The configured license should have a sufficient number of activations for all pod running MD Core, each pod counts as 1 activation. Terminating pods will also deactivate the respective MD Core instance.
- By default, a PostgreSQL database is deployed alongside the MD Core deployment with the same credentials as set in the values file
- In a production environment it's recommended to use an external service for the database (like Amazon RDS) and set `deploy_with_core_db` to false in order to not deploy an in-cluster database
- The deployed MD Core pod has a startup container that will wait for a database connection before allowing MD Core to start

### Configuration changes roll the pods

The pods read their settings as environment variables at startup, so they must be restarted to pick up a change. The chart does this itself: each md-core pod template carries a `checksum/config` annotation (a hash of the chart's ConfigMaps: `env`, `MDCORE_*`, `STORAGE_PATH`, `MD_INSTANCE_SLOT*`, `CONFIG_IMPORT_*`), and the pods that read the license key also carry `checksum/license-key` (a SHA-256 of `mdcore_license_key`, never the key itself). When one of these values changes, `helm upgrade` (or Flux / ArgoCD) changes the pod template and Kubernetes does a rolling restart; no `kubectl rollout restart` is needed. `postgres-core` carries no checksum: it does not use these settings, and with its RollingUpdate strategy a restart would start a second PostgreSQL on the same ReadWriteOnce volume. Values that do not change leave the hashes as they are, so a sync with no change does not restart anything.

Not covered:
- The generated credentials (`db_password`, `mdcore_password`, `mdcore_api_key`, ...). They are only used to set up the database and MD Core on the first start, and ArgoCD renders them at random on every sync (it has no Helm `lookup`), so hashing them would restart the pods on every sync.
- `additional_secrets`, and ConfigMaps and Secrets the chart does not create (`mountConfig`, `extraVolumes`, TLS Secrets). Restart the pods yourself after changing them, or use a tool such as [Reloader](https://github.com/stakater/Reloader).

### Storage and stateless design

| Component | Persistent data | Default mount | Environment variable |
| --------- | ----------------- | ------------- | -------------------- |
| `md-core` | Sanitized, DLP-processed, and quarantined files | `STORAGE_PATH` (`/metadefendercore`) | `STORAGE_PATH` (from `mdcore-env` ConfigMap) |
| `postgres-core` | PostgreSQL database | `/var/lib/postgresql` (PGDATA is a version-scoped subdir) | N/A (use external DB in production) |

- **Default (`storage_provisioner: hostPath`)**: Each component with `persistentDir` gets a dedicated directory on the node under `hostPathPrefix/<component-name>`. Pods can be recreated; data survives on the same node.
- **PVC mode**: Set `storage_provisioner` to `custom` (or any value other than `hostPath`). Ensure each component's `storage_name` matches a PVC from the `pvc` list (for example `postgres-core` and `md-core-storage`).
- **Stateless MD Core** (no file-storage persistence): Set `core_components.md-core.persistentDir` to `null` and omit or clear `STORAGE_PATH` if the deployment does not use CDR/DLP/quarantine file retention.
- **External database only**: Set `deploy_with_core_db: false` and point `MDCORE_DB_HOST` at your managed PostgreSQL service.

See [MD Core Docker environment variables](https://www.opswat.com/docs/mdcore/container-deployment/docker-image-published-on-opswat-docker-hub) for `STORAGE_PATH` semantics.

### Database upgrade in an initContainer

For **remote/shared PostgreSQL** (`MDCORE_DB_MODE=4`), set `env.UPGRADE_DB` to `"true"` when upgrading the Core image against an existing database. The chart then:

1. Keeps the existing `check-db-ready` initContainer.
2. Adds an `upgrade-db` initContainer with `MDCORE_RUN_MODE=upgrade-only` that runs the DB upgrade and exits.
3. Sets `UPGRADE_DB_SKIP=true` on the main `md-core` container so startup skips in-process upgrade and uses standard liveness/readiness probe timings.

Both initContainer and main container mount the same `STORAGE_PATH` volume so Postgres credential files can be exchanged via `STORAGE_PATH/sharedb`. If `md-core` has no storage configured, the chart auto-provisions an `emptyDir` at `STORAGE_PATH`.

**Requirements:**

- Core image **5.23.0+** with DB upgrade initContainer support (`MDCORE_RUN_MODE`, `UPGRADE_DB_SKIP`).
- Remote DB mode only — the initContainer path is not enabled for other `MDCORE_DB_MODE` values.
- Set `env.MDCORE_UPGRADE_FROM_DB_NAME` to the source database name before upgrade.

Example:

```console
helm upgrade --install my_mdcore ./helm_charts/mdcore \
  --set env.UPGRADE_DB=true \
  --set env.MDCORE_UPGRADE_FROM_DB_NAME=metadefender_core \
  --set core_components.md-core.image=opswat/metadefendercore-debian:5.25.0
```

When `env.UPGRADE_DB` is `false` (default), behaviour is unchanged — DB upgrade runs inside the main container on first start.

## StatefulSet (opt-in)

By default md-core runs as a Deployment, so every pod gets a random name. `MD_INSTANCE_NAME` is derived from the pod name and a license activation binds to it, so a restarted pod looks like a new instance. Set `statefulset.enabled: true` to run md-core as a StatefulSet instead (`templates/statefulset-template.yml`):

- Stable pod names (`md-core-0`, `md-core-1`, ...) and a governing headless Service `md-core-headless`. The regular `md-core` Service, the Ingress, the Gateway and the OpenShift Route are unchanged.
- `statefulset.volumeClaimTemplate.enabled: true` (needs `core_components.md-core.persistentDir`) gives each replica its own PVC instead of one volume shared by all of them.
- `postgres-core` always stays a Deployment. KEDA targets the StatefulSet when it is enabled.

```console
helm install mdcore ./mdcore --set statefulset.enabled=true
helm install mdcore ./mdcore -f mdcore-statefulset-values.yml   # with persistentDir and one PVC per replica
```

A running workload cannot change kind in place, and a live StatefulSet rejects changes to `volumeClaimTemplates`: reinstall, or delete the old Deployment/StatefulSet first (`kubectl delete statefulset md-core --cascade=orphan` keeps the pods).

## Backup/restore ready deployment (built-in database)

`mdcore-dr-values.yml` runs every md-core pod with MD Core's built-in PostgreSQL (`MDCORE_DB_MODE: "1"`, `MDCORE_DB_TYPE: local`) and no `postgres-core`. All the state of an instance lives under `/opt/ometascan/core_data`, which the file puts on one PVC per replica through the StatefulSet:

| Path under `/opt/ometascan/core_data` | Content |
| ------------------------------------- | ------- |
| `var/lib/ometascan/pg_data` | The database: configuration, scan history, users |
| `var/lib/ometascan/quarantine`, `sanitized`, `dlp`, `filestore` | Quarantined, sanitized and DLP-processed files |
| `var/lib/ometascan/engines` | Engines and definitions |
| `ometascan_postgres.cat`, `ometascan_postgres.dat` | Encrypted credentials of the built-in database |

A snapshot of that PVC holds the database and its files at the same point in time, so a backup of the namespace (Secrets, ConfigMaps, StatefulSet and PVCs) with a tool such as Velero contains everything an instance needs. Restoring it into another cluster or region also requires:

- **Volume data the destination can read.** A plain CSI snapshot stays on the source storage backend. Enable Velero's snapshot data movement (`snapshotMoveData` / `--snapshot-move-data`, with the node agent installed) so the data is copied into the backup storage location, or use a snapshot backend the destination can reach.
- **Matching storage on the destination.** A compatible CSI StorageClass (map a different name with Velero's change-storage-class ConfigMap) and access to the same object storage, replicated to the destination region.
- **A validated procedure.** Run a restore drill and check that MD Core starts with its configuration, scan history and quarantined files before you rely on it.

```console
helm install mdcore ./mdcore -f mdcore-dr-values.yml --set mdcore_license_key=<KEY>
```

- Each replica is an independent MD Core with its own database, history and license activation. Configuration is not shared between replicas: apply it to each one, for example with the configuration import (`MDCORE_CONFIG_IMPORT_FILE`).
- With `MDCORE_DB_TYPE: local` the chart leaves out the `check-db-ready` initContainer, because the database only starts inside the md-core container. Other initContainers are kept.
- Use a StorageClass backed by a CSI driver: `hostPath` volumes cannot be backed up by Velero.

## Service mesh (opt-in)

The chart can run MD Core inside an Istio service mesh with mutual TLS. Everything is
**off by default**: with `mesh.enabled: false` the chart renders exactly what it rendered
before mesh support existed. The chart does **not** install Istio or Linkerd — install the
mesh first, the same way the Gateway API recipes expect Gateway API CRDs to be present.

```console
helm install my_mdcore ./mdcore -f mdcore-istio-sidecar-values.yml   # sidecar mode
helm install my_mdcore ./mdcore -f mdcore-istio-ambient-values.yml   # ambient mode
```

> Not to be confused with `mdcore-gateway-istio-values.yml`, which puts MD Core **behind** an
> Istio ingress Gateway (Gateway API) and says nothing about mTLS between workloads. The two are
> independent and can be combined: the gateway recipe handles north-south traffic, the recipes
> here handle east-west traffic inside the mesh.

### Supported versions

| Component | Requirement | Why |
|-----------|-------------|-----|
| Kubernetes | **>= 1.33** | `SidecarContainers` is **GA** from 1.33, so native sidecars need no Istio flag (alpha 1.28, beta 1.29-1.32) |
| Istio | **>= 1.27** | 1.27 is the first release whose injector enables native sidecars **by default** (`ENABLE_NATIVE_SIDECARS` was opt-in up to 1.26). The proxy must start before `check-db-ready` |

**Both halves are required, and the chart can only check one of them.** Native sidecar
injection happens when Kubernetes is 1.33+ *and* Istio is 1.27+. The chart sees the
Kubernetes version and refuses below 1.33; it cannot see the istiod version, so Istio
1.26 or older on a 1.33+ cluster renders without complaint and then deadlocks exactly the
same way. On such a pairing, install Istio with `ENABLE_NATIVE_SIDECARS=true` and set
`mesh.nativeSidecars: true`, or move to Istio 1.27+.

Istio 1.22 is a hard floor regardless: the chart emits `PeerAuthentication` as
`security.istio.io/v1`, which 1.21 and older do not serve (they serve `v1beta1` only), so
`mtls.create: true` there fails with "no matches for kind".

Verified on Kubernetes 1.31 (below the floor, reproduces the deadlock) and 1.36.5
(above it, no flag needed). At the time of writing, upstream supports
1.35-1.37; EKS and AKS offer 1.35-1.37 in standard support; GKE serves 1.35 stable,
1.36 regular and 1.37 rapid — so the 1.33 floor costs nothing on any managed platform.

**On Kubernetes 1.29-1.32** (below the floor), the injector does **not** emit native
sidecars even on Istio 1.27+ — verified on Istio 1.27.0 with Kubernetes 1.31, where the
stock `istioctl install` still injects `istio-proxy` as a regular container. The same
applies on any Kubernetes version when Istio is 1.26 or older. There, install or
upgrade Istio with the flag set:

```console
istioctl install --set profile=default \
  --set values.pilot.env.ENABLE_NATIVE_SIDECARS=true
```

Verify it took effect — `istio-proxy` must appear under `initContainers` with
`restartPolicy: Always`, ahead of `check-db-ready`:

```console
kubectl -n <ns> get pod -l app=md-core \
  -o jsonpath='{range .spec.initContainers[*]}{.name}{" "}{.restartPolicy}{"\n"}{end}'
# istio-init
# istio-proxy Always      <- native sidecar
# check-db-ready
```

This floor is not cosmetic. md-core waits for its database in a `check-db-ready`
initContainer. Under classic sidecar injection every initContainer runs to completion
*before* any regular container starts, and `istio-proxy` is a regular container — so that
probe runs with no mesh, is refused by the database's inbound sidecar under
`PeerAuthentication` STRICT, and the pod sits in `Init:0/2` printing `waiting for database`
indefinitely. This is not theoretical - it reproduces on a stock Istio install. Native
sidecar containers start the proxy first and the probe then logs
`postgres-core:5432 - accepting connections`.

Ambient mode is unaffected: nothing is injected into the pod, ztunnel captures traffic at
the node, so initContainers are meshed like any other traffic. Ambient needs a ztunnel
DaemonSet, so it is **not** available on AWS Fargate — use sidecar mode there.

### Enabling mTLS

```yaml
mesh:
  enabled: true
  mtls:
    create: true     # render a namespace-wide PeerAuthentication
    mode: STRICT     # STRICT | PERMISSIVE | DISABLE
```

Injection itself is driven by **namespace labels**, which live outside this chart:

```console
kubectl label namespace <ns> istio-injection=enabled          # sidecar mode
kubectl label namespace <ns> istio.io/dataplane-mode=ambient  # ambient mode
```

Because of that, `mesh.enabled: false` is not a safety switch — it controls only what the
chart renders. A namespace labelled for injection still gets sidecars, and the deadlock
above still applies there.

#### STRICT breaks direct LoadBalancer and NodePort access

Under `STRICT`, MD Core only accepts connections that carry a mesh identity. A cloud load
balancer is not a mesh workload, so its traffic arrives as plaintext from outside the mesh
and md-core's inbound proxy drops it. **Every `mdcore-*-values.yml` recipe that sets
`service_type: LoadBalancer` loses external access the moment `mesh.mtls.create` is enabled**,
and it fails silently — the load balancer provisions, health checks are irrelevant, and
clients simply get no response.

Measured on AKS with an internal load balancer, three probes against the same Service:

| Client | Target | Result |
|--------|--------|--------|
| pod **in** the mesh | Service ClusterIP | `200` |
| pod **outside** the mesh | Service ClusterIP | no response |
| pod **outside** the mesh | load balancer IP | no response |

The load balancer is working correctly; mTLS is doing exactly what it was asked to do. The
same applies to `NodePort`, and to `kubectl port-forward` only by accident — that arrives over
loopback, which Istio does not capture, so it keeps working and is **not** a test of the mesh.

> **The load balancer will report the target as healthy anyway.** Measured on EKS: the NLB
> created from `mdcore-aws-eks-values.yml` registered its target as `healthy` while every
> request through it returned nothing. Its health check is `HealthCheckProtocol: TCP` with no
> path — a connect-only check — and under STRICT the receiving proxy *accepts* the TCP
> connection and only drops it when no mTLS handshake follows. The check therefore passes on a
> connection that will never carry traffic.
>
> So monitoring shows green while Core is unreachable, and nothing logs an error. Do not treat
> a healthy target group as evidence that Core is reachable under STRICT — test with a real
> request, from outside the mesh, as the table above does.

Two supported ways to expose Core under STRICT:

1. **Through a mesh gateway** — `exposure.mode: gateway` with `gateway.className: istio`. The
   gateway is itself a meshed workload, so gateway-to-Core is mTLS and external clients reach
   the gateway normally. This is what the canary recipe does, and it is the recommended path.
2. **A port-level exception**, if a LoadBalancer Service is genuinely required:

   ```yaml
   mesh:
     extraObjects:
       - apiVersion: security.istio.io/v1
         kind: PeerAuthentication
         metadata:
           name: mdcore-rest-permissive
         spec:
           selector:
             matchLabels:
               app: md-core
           mtls:
             mode: STRICT
           portLevelMtls:
             8008:
               mode: PERMISSIVE
   ```

   Understand the cost: traffic on that port is no longer required to be encrypted or
   identified, and `AuthorizationPolicy` can no longer gate it.

#### STRICT also breaks the OpenShift Route

The OpenShift router pods run in `openshift-ingress`, outside the mesh, and forward plaintext
HTTP to `md-core:8008` — so a Route is the third instance of the same failure, and on
OpenShift it is the one that matters, because the Route is the only exposure path
`mdcore-openshift.yml` offers.

Measured on OpenShift Local (OKD 5.0, Kubernetes 1.36) with Istio 1.31 (Sail Operator) and
`mdcore-openshift.yml` + `mdcore-istio-sidecar-values.yml`:

| Route backend | External `curl https://<route-host>/readyz` | Route status |
|---------------|---------------------------------------------|--------------|
| `md-core:8008`, STRICT, no exception | **`502 Bad Gateway`** | `Admitted=True`, endpoint `ready=true` |
| `md-core:8008`, STRICT + port-level PERMISSIVE on 8008 | `200` | `Admitted=True` |
| in-namespace Istio gateway → `md-core:8008`, STRICT, no exception | `200` (`server: istio-envoy`) | `Admitted=True` |

Unlike the load balancer case the client does get an answer — the router itself returns
`502` — but the Route still **reports healthy**: it is admitted and its endpoint is ready, so
nothing on the OpenShift side flags the outage.

Both remedies work without changing `exposure.mode`, which `mdcore-openshift.yml` requires
to stay `route`:

1. **Point the Route at a mesh gateway (recommended — STRICT stays complete).** Run an Istio
   ingress gateway in the release namespace and aim `core_route` at it instead of at md-core.
   Router-to-gateway is plaintext at the mesh edge; gateway-to-Core is mTLS. Everything is
   chart values:

   ```yaml
   core_route:
     service: mdcore-mesh-gw
     port: 8080
   mesh:
     extraObjects:
       - apiVersion: v1
         kind: Service
         metadata: { name: mdcore-mesh-gw }
         spec:
           selector: { istio: mdcore-mesh-gw }
           ports: [ { name: http, port: 8080, targetPort: 8080, appProtocol: http } ]
       - apiVersion: apps/v1
         kind: Deployment
         metadata: { name: mdcore-mesh-gw }
         spec:
           selector: { matchLabels: { istio: mdcore-mesh-gw } }
           template:
             metadata:
               annotations: { inject.istio.io/templates: gateway }
               labels: { istio: mdcore-mesh-gw, sidecar.istio.io/inject: "true" }
             spec:
               containers:
                 - name: istio-proxy
                   image: auto            # filled in by Istio's gateway injection
                   securityContext:
                     runAsNonRoot: true
                     allowPrivilegeEscalation: false
                     capabilities: { drop: [ALL] }
                     seccompProfile: { type: RuntimeDefault }
       - apiVersion: networking.istio.io/v1
         kind: Gateway
         metadata: { name: mdcore-mesh-gw }
         spec:
           selector: { istio: mdcore-mesh-gw }
           servers: [ { port: { number: 8080, name: http, protocol: HTTP }, hosts: ["*"] } ]
       - apiVersion: networking.istio.io/v1
         kind: VirtualService
         metadata: { name: mdcore-mesh-gw }
         spec:
           hosts: ["*"]
           gateways: [mdcore-mesh-gw]
           http: [ { route: [ { destination: { host: md-core, port: { number: 8008 } } } ] } ]
   ```

   The gateway pod runs under `restricted-v2` like the rest of the release.

2. **The port-level exception** from the list above, unchanged. It is simpler, and it carries
   the cost described there.

### OpenShift

Validated with `mdcore-openshift.yml` on OpenShift Local (OKD 5.0, Kubernetes 1.36), with
Istio 1.31 installed two ways — the **Sail Operator**, which is the upstream of OpenShift
Service Mesh 3.x, and plain `istioctl install --set profile=openshift`. The OpenShift
overrides and the mesh overrides compose without changes:

| Mode | Result |
|------|--------|
| Sidecar, STRICT, native sidecars (Sail and `istioctl`) | all smoke-test checks pass; file scan returns a verdict |
| Ambient, STRICT | all checks pass, after the two cluster prerequisites below |
| Canary 90/10, through an Istio Gateway (not the Route — see below) | 300 requests, 270 / 30, no non-`200` |

**`restricted-v2` is unchanged.** md-core, postgres-core and the gateway above all keep
running under `restricted-v2` with the mesh on. Classic injection's `istio-init` container
needs `NET_ADMIN`/`NET_RAW`, which `restricted-v2` denies, so on OpenShift the mesh must use
the **istio-cni** plugin — OpenShift Service Mesh 3, the Sail Operator and the `openshift`
istioctl profile all do. The pod then gets a lightweight `istio-validation` init container
in place of `istio-init`, so the verification command above prints:

```console
# istio-validation
# istio-proxy Always      <- native sidecar
# check-db-ready
```

The privileges move to the mesh's own node agents — the istio-cni DaemonSet (and ztunnel in
ambient mode) runs under the `privileged` SCC in its own namespace. That is the mesh
installation, not this chart; nothing in the MD Core release is pushed off `restricted-v2`.

**Injection** works with the standard namespace label (`istio-injection=enabled`) on OpenShift
Service Mesh 3 / Sail. OpenShift Service Mesh 2.x (`ServiceMeshControlPlane`) was not tested;
it expects a `sidecar.istio.io/inject: "true"` pod annotation, which `pod_annotations` renders
on the pod template.

**Ambient mode has two cluster-level prerequisites on OpenShift**, both outside the chart:

- OVN-Kubernetes must use **local gateway mode**. In the default shared gateway mode the
  kubelet's readiness probes bypass the host rule that exempts them from ztunnel, are dropped
  under STRICT, and md-core never becomes Ready (`Readiness probe failed ... context deadline
  exceeded`) even though `/readyz` answers `200` from inside the pod:

  ```console
  oc patch network.operator.openshift.io cluster --type=merge \
    -p '{"spec":{"defaultNetwork":{"ovnKubernetesConfig":{"gatewayConfig":{"routingViaHost":true}}}}}'
  ```

- If ztunnel runs in its own namespace (the Sail Operator layout), istiod must be told to
  trust it — `spec.values.pilot.trustedZtunnelNamespace: ztunnel` on the `Istio` resource.
  Otherwise ztunnel cannot obtain workload certificates (`request impersonation authentication
  failure` in the ztunnel log) and `check-db-ready` waits forever.

Red Hat lists ambient mode as Technology Preview in OpenShift Service Mesh 3.2.

**Canary is not available through a Route.** `templates/exposure/route.yaml` renders a single
backend with `weight: 100` and no `alternateBackends`, so the weighted split in
[Canary traffic splitting](#canary-traffic-splitting) cannot be expressed through the
Route the recipe uses. OpenShift Routes support `alternateBackends` natively — this is a chart
gap, not a platform limitation.

Until that gap is closed, a canary on OpenShift has to go through an Istio Gateway, which
departs from the shipped recipe. Measured on the same cluster: `mdcore-canary-values.yml` with
an explicit hostname in `exposure.defaults.hostnames`, an OpenShift Route in front of the
gateway Service, and `md-core-canary` built from `md-core` **including the
`mdcore-openshift.yml` overrides** (security context, `/metadefendercore` volume, the custom
`check-db-ready`) — 300 external requests split **270 / 30** with no non-`200` responses, and
every pod, the gateway included, stayed on `restricted-v2`. Two details matter on OpenShift:

- Without the OpenShift overrides on the canary component it does not start under
  `restricted-v2`; copy the merged `md-core` block, not the chart default.
- Where the cluster has no LoadBalancer implementation (OpenShift on bare metal, OpenShift
  Local), the Gateway stays `PROGRAMMED=False` with its Service pending. Ask Istio for a
  ClusterIP Service through the Gateway's own annotations — `exposure.gateway.annotations`,
  not `exposure.gateway.infrastructure.annotations`, which Istio does not read for this — and
  put a Route in front of it:

  ```yaml
  exposure:
    gateway:
      annotations:
        networking.istio.io/service-type: ClusterIP
  ```

  ```console
  oc create route edge mdcore-canary --service=core-gateway-istio --port=80 \
    --hostname=<the hostname in exposure.defaults.hostnames>
  ```

The canary needs a second licence activation — a key with a single slot leaves
`md-core-canary` unable to activate.

### Ports and probes

When `mesh.enabled` is true the chart derives `appProtocol` on every Service port — `http`
for md-core, `https` when `core_components.md-core.tls.enabled` is set, `tcp` for the
database — so Istio does not have to fall back to automatic protocol detection. Override
per port when needed:

```yaml
core_components:
  md-core:
    ports:
      - port: 8008
        appProtocol: http
        name: http-rest      # optional; defaults to the port number, as before
```

The database port is taken from `MDCORE_DB_PORT`; there is no separate mesh setting to
keep in sync. This matters because only `postgres-core` carries an `is_db` flag — a
component without one, such as the `cloud-sql-proxy` in
`mdcore-gcloud-sqlproxy-values.yml`, is marked `tcp` purely because its port matches.
Were the two to drift, that port would be advertised as `http`, Istio would apply HTTP
handling to the PostgreSQL wire protocol, and it would surface at runtime as a database
fault rather than a mesh fault. (`mesh.dbPort` is still honoured if an existing values
file sets it, but it is no longer needed and no longer shipped in `values.yaml`.)

The `httpGet` liveness and readiness probes on `/readyz` keep working under STRICT without
any change: Istio rewrites HTTP probes through the proxy's own port by default.

### Pod annotations

`pod_annotations` applies to every mdcore pod; `core_components.<name>.pod_annotations`
overrides it per component. Use it for any Istio per-pod setting, for example
`proxy.istio.io/config`.

### Below the version floor

The chart **refuses to render** `mesh.enabled: true` in sidecar mode below Kubernetes
1.33 rather than producing a Deployment that deadlocks at `Init:0/2`. `helm install`
fails with a message naming the three ways out:

| Way out | How |
| --- | --- |
| Raise the cluster | Kubernetes 1.33+ **with Istio 1.27+**, see [Supported versions](#supported-versions) |
| Use the ambient dataplane | `mesh.mode: ambient` — no pod sidecar, so initContainer ordering never applies |
| Keep sidecars below the floor | install Istio with `ENABLE_NATIVE_SIDECARS=true`, then set `mesh.nativeSidecars: true` |

**The guard covers the Kubernetes half only.** Istio 1.26 or older on a 1.33+ cluster
passes the guard and still deadlocks, because that injector leaves `ENABLE_NATIVE_SIDECARS`
off. Check it before relying on the mesh for the database hop:

```console
kubectl -n <ns> get pod -l app=md-core \
  -o jsonpath='{range .spec.initContainers[*]}{.name}{" "}{.restartPolicy}{"\n"}{end}'
# istio-proxy Always      <- native sidecar; if istio-proxy is missing here, it is a
#                            regular container and check-db-ready will hang
```

`mesh.nativeSidecars` is an acknowledgement, not a switch: the chart cannot see how Istio
was installed, so setting it asserts that `istio-proxy` will be injected as a native
sidecar. Setting it on a cluster where that is not true restores the deadlock. The guard
is scoped to the mesh — with `mesh.enabled: false` the chart installs on any supported
Kubernetes version as before.

Taking the database hop out of the mesh is not recommended, and the chart does not surface
it in `values.yaml`. Any such exception is pod-wide and permanent rather than limited to
startup, so database credentials and scan metadata would travel in plaintext on the pod
network for the life of the pod, no mesh telemetry would cover that hop, and
`AuthorizationPolicy` could no longer gate the database port.

Postgres native TLS is not an alternative: `postgres-core.tls.enabled` only mounts MD
Core's own serving certificate, which the stock `postgres` image does not use.

### Canary traffic splitting

`exposure.routes[].backends` takes a weighted list, rendered into the Gateway API
`HTTPRoute`. This is plain Gateway API, so it works under Istio, Envoy Gateway and Linkerd
alike — no mesh-specific CRD is involved. See `mdcore-canary-values.yml`.

```yaml
exposure:
  mode: gateway
  gateway:
    className: istio
  routes:
    - backends:
        - { name: md-core,        port: 8008, weight: 90 }
        - { name: md-core-canary, port: 8008, weight: 10 }
```

> **Canary is only valid between builds that share a database schema.**
> MD Core runs schema migrations on startup and there is no staged or backward-compatible
> migration mechanism, so a canary pod on a newer build migrates the shared database while
> the traffic still on the old build runs against a schema it was never tested against.
> Restrict canary to hotfixes, config-only changes and engine package updates. For a
> version upgrade with a migration, use the in-place upgrade procedure in
> [Database upgrade in an initContainer](#database-upgrade-in-an-initcontainer) instead.

The canary workload is a second entry in `core_components`, not a second Helm release.
`mdcore-env` and the `mdcore-*` secrets are fixed-named singletons, so installing the
chart twice into one namespace fails on ownership before anything is created. Copy
`core_components.md-core` from `values.yaml`, change `name` and `image`, and add it under
`core_components.md-core-canary`; it shares the release's config, secrets and database and
gets its own Deployment and Service for the route to split on.

Gateway API weights are **relative, not percentages** — each backend gets
`weight / sum(weights)` of the traffic. Setting the canary to `100` while stable is still
`90` sends about 53% to the canary, not all of it. Set both ends of the split:

| Action | `md-core` | `md-core-canary` |
|---|---|---|
| Roll back | `90` (unchanged) | `0` |
| Promote | `0` | `100` |

After promoting, retire the canary component and move its image onto `md-core`, so the
route goes back to a single backend.

### Linkerd

The `mesh` block's annotations and labels are generic, so Linkerd can be driven through
`mesh.podLabels` and `pod_annotations`. Differences worth knowing:

- Linkerd's mTLS is automatic between meshed pods; there is no `PeerAuthentication`
  equivalent, so `mesh.mtls` is Istio-only. Leave `mtls.create` false under Linkerd.
- Linkerd's default opaque-ports list already includes 5432, so the database hop is handled
  as opaque TCP and still gets mTLS.
- `linkerd-proxy` is a regular container, so the same initContainer ordering problem
  applies; recent Linkerd versions support native sidecars and resolve it the same way.
- The canary split above works unchanged, because it is Gateway API rather than Istio CRDs.

## GitOps (ArgoCD / Flux)

The chart can be deployed with a pull-based GitOps tool. Examples are in [`gitops/`](gitops/): `mdcore-argocd-application.yaml` (ArgoCD `Application`) and `mdcore-flux-helmrelease.yaml` (Flux `GitRepository` + `HelmRelease`). ArgoCD pulls the chart from the GitHub Helm repository; Flux takes it from the release tag of the Git repository, because Flux rejects the chart name `metadefender_core` (underscore) used in the Helm repository. **An upgrade is a change of the chart version in Git** (`targetRevision` for ArgoCD, the `GitRepository` tag for Flux).

The chart's secret handling is unchanged: the admin password, database passwords and API key are generated with `randAlphaNum` the first time, and kept on later upgrades by looking up the existing Secret (`lookup`). That is why the two tools need different treatment:

- **Flux** runs real Helm, so `lookup` works and nothing special is needed. To pin the license key or passwords, put them in a Secret managed outside Git in plain text (SOPS, Sealed Secrets, External Secrets) and load it with `valuesFrom`, as in the example.
- **ArgoCD** renders with `helm template`, where `lookup` returns nothing, so each render contains new random Secret values. The example therefore uses `ignoreDifferences` on the chart's Secrets (`mdcore-cred`, `mdcore-postgres-cred`, `mdcore-db-private-cred`, `mdcore-api-key`, and `mdcore-stack-configs`, which holds the same credentials when `IGNITION_JSON: true`) together with `RespectIgnoreDifferences=true`: these generated Secrets are created on the first sync and never overwritten after that, so the database password and API key stay stable. The license Secret (`mdcore-license-key`) is deliberately **not** ignored, so the license key can be corrected or rotated through values. Alternatively set `mdcore_password`, `db_password`, `mdcore_db_private_password`, `mdcore_api_key` and `mdcore_license_key` explicitly through a values file kept outside Git in plain text (for example with the helm-secrets or Argo CD Vault Plugin).

> **`mdcore-stack-configs` is not only credentials.** With `IGNITION_JSON: true` that Secret is a single blob that also carries settings: `global/dbmode`, `dbserver/type`, `dbserver/host`, `dbserver/port` and the `config/import` entries. ArgoCD cannot ignore part of a blob, so ignoring the Secret freezes those settings at their first-sync values — a later change to `MDCORE_DB_HOST` or to the import file reaches the `mdcore-env` ConfigMap but never this Secret. Two ways out, both in the example file: keep the ignore entry and, when such a setting really changes, delete the Secret and sync (the credentials are then regenerated, so the pods restart); or **pin the credentials** (`db_password`, `mdcore_password`, `mdcore_db_private_password`, `mdcore_api_key`) from a values file kept outside Git, which makes the render deterministic — then drop the `mdcore-stack-configs` entry and the settings reconcile on every sync.

Pin the chart version to **5.25.0 or later** in the examples. Earlier charts do not annotate the pods with the configuration and license checksums, so a GitOps change to a value or to the license key updates the ConfigMap or Secret and leaves the running pods on the old one until something else restarts them.

**Upgrading through Git.** Change the chart version (`targetRevision` for ArgoCD, the `GitRepository` `ref.tag` for Flux) and, in the same commit, set `env.UPGRADE_DB: "true"` and `env.MDCORE_UPGRADE_FROM_DB_NAME` (the name of the database being migrated from, `metadefender_core` for a first installation). The migration then runs in the `upgrade-db` initContainer (see *Database upgrade in an initContainer*). Changing only the version makes the in-container migration outlast the liveness probe, and the pod restarts in a loop. In shared database mode the upgrade is not zero-downtime.

Set the license key at the first sync (a Secret value or `mdcore_license_key`); no manual `kubectl`, UI or API step is needed after that. See `mdcore_license_key` and the other credentials in the Configuration table below.

## PodDisruptionBudget

The chart renders a `PodDisruptionBudget` (`policy/v1`, `templates/pdb-template.yml`) for `md-core` so that voluntary disruptions (`kubectl drain`, cluster upgrades, autoscaler scale-down) never evict every replica at once. It works with both the Deployment and the opt-in StatefulSet.

- **Only for multi-replica installs.** It is rendered when `core_components.md-core.replicas > 1`, or when `keda.enabled` is `true` and `keda.minReplicas > 1`. With a single replica no PDB is created, so a node drain is never blocked.
- **The database is never covered.** `postgres-core` always runs one replica.
- **Default:** `pdb.enabled: true`, `pdb.maxUnavailable: 1` — at most one `md-core` pod is evicted at a time. Set `pdb.minAvailable` (integer or percentage) instead if you prefer; when set, it takes precedence over `maxUnavailable` because a PDB accepts only one of the two.

| Parameter | Description | Default |
| --------- | ----------- | ------- |
| `pdb.enabled` | Render the PodDisruptionBudget for multi-replica workloads | `true` |
| `pdb.maxUnavailable` | Maximum pods that can be unavailable during a voluntary disruption | `1` |
| `pdb.minAvailable` | Minimum pods that must stay available; overrides `maxUnavailable` when set | `null` |

Example (`mdcore-pdb-values.yml`):

```console
helm install mdcore ./mdcore -f mdcore-pdb-values.yml --set mdcore_license_key=<SET_LICENSE_KEY>
kubectl get pdb md-core-pdb
```

Keep `maxUnavailable` lower than the replica count (and `minAvailable` lower than it, too), otherwise a drain can never complete. Every replica consumes one license activation.

## KEDA Autoscaling

The chart can deploy a KEDA `ScaledObject` for the `md-core` Deployment. KEDA autoscaling is **disabled by default**; enable it by setting `keda.enabled` to `true`.

KEDA polls the MD Core `/stat/nodes` API through the in-cluster `md-core` service and reads raw scan slot counts from the first entry in `statuses`. The default formula converts those raw values into used-slot percentage:

```text
((total_slots - available_slots) * 100) / total_slots
```

By default, `keda.targetValue` is `80`, which means scaling starts when used slots are at or above 80%, or when available slots drop below 20%.

To inspect the API response and confirm the JSON paths for your deployment, call `/stat/nodes` with the MD Core API key:

```console
APIKEY=$(kubectl get secret mdcore-api-key -n <namespace> -o jsonpath='{.data.value}' | base64 -d)

kubectl exec -n <namespace> deploy/md-core -- \
  curl -sS -H "apikey: ${APIKEY}" http://127.0.0.1:8008/stat/nodes
```

The default values expect a response shape like:

```json
{
  "statuses": [
    {
      "scan_queue_details": {
        "available_slots": 500,
        "total_scan_queue": 500
      }
    }
  ]
}
```

### Requirements

- **KEDA** must be installed in the cluster.
- The `/stat/nodes` response must expose the fields configured by `keda.availableSlotsValueLocation` and `keda.totalSlotsValueLocation`.
- Each additional `md-core` pod consumes **one license activation**. Ensure your license has enough activations for `keda.maxReplicas`.

When running multiple replicas behind an ingress, keep session affinity enabled (see `core_ingress.ingress_annotations`).

### Example

```console
helm upgrade --install my_mdcore ./helm_charts/mdcore \
  --set keda.enabled=true \
  --set keda.minReplicas=2 \
  --set keda.maxReplicas=5 \
  --set keda.targetValue=80 \
  --set mdcore_license_key=<SET_LICENSE_KEY>
```

## Configuration

The following table lists the configurable parameters of the Metadefender core chart and their default values.

| Parameter                | Description             | Default        |
| ------------------------ | ----------------------- | -------------- |
| `mdcore_user` | Initial admin user for the MD Core web interface | `"admin"` |
| `mdcore_password` | Initial admin password for the MD Core web interface, if not set it will be randomly generated | `null` |
| `core_db_user` | PostgreSQL database username | `"postgres"` |
| `core_db_password` | PostgreSQL database password, if not set it will be randomly generated | `null` |
| `mdcore_db_private_user` | MD Core private database role. Without a predefined role MD Core creates one `usr_<sha1(instance name)>` role per instance name and drops it on shutdown, so a pod taking over an instance name loses its privileges and exits — a predefined shared role is required whenever `MD_INSTANCE_SLOTS` is set | `"mdcore_private_user"` |
| `mdcore_db_private_password` | Password for that role, if not set it will be randomly generated the same way as `core_db_password` and kept in the `mdcore-db-private-cred` secret across upgrades | `null` |
| `mdcore_api_key` | 36 character API key used for the MD Core REST API, if not set it will be randomly generated | `null` |
| `mdcore_license_key` | A valid license key, **this value is mandatory** | `"<SET_LICENSE_KEY_HERE>"` |
| `activation_server` | URL to the OPSWAT activation server, this value should not be changed | `"activation.dl.opswat.com"` |
| `MDCORE_REST_PORT` | Default port for the MD Core service | `"8008"` |
| `MDCORE_DB_MODE` | Database mode | `"4"` |
| `MDCORE_DB_TYPE` | Database type | `"remote"` |
| `MDCORE_DB_HOST` | Hostname / entrypoint of the database, this value should be changed any if using an external database service | `"postgres-core"` |
| `MDCORE_DB_PORT` | Port for the PostgreSQL Database | `"5432"` |
| `STORAGE_PATH` | Container path for sanitized, DLP, and quarantined files; must match `core_components.md-core.persistentDir` when persistence is enabled | `"/metadefendercore"` |
| `MD_INSTANCE_SLOTS` | Size of the stable instance-name pool for shared-database mode. When set, each pod claims a name from `<MD_INSTANCE_SLOT_PREFIX>-0`..`-(N-1)` instead of using its pod name, so a restarted pod keeps its `instance_id` and its per-instance settings. Size it at or above the maximum replica count plus the rolling-update surge — `keda.maxReplicas` when autoscaling is enabled. A slot is a PostgreSQL session-level advisory lock, so it needs no schema and works from the very first pod, and the server frees it the moment the holding session ends. `null` keeps the pod-name behaviour and writes none of these keys | `null` |
| `MD_INSTANCE_SLOT_PREFIX` | Prefix for slot names. Give each deployment sharing one database its own prefix | `"md-core"` |
| `MD_INSTANCE_SLOT_DB` | Database the lock session connects to. Advisory locks are scoped to one database, so every pod of a deployment must use the same one; it only needs `CONNECT` and nothing is written to it | `"postgres"` |
| `MD_INSTANCE_SLOT_WAIT_SECONDS` | Total budget for claiming a slot, retried within it | `"120"` |
| `MD_INSTANCE_SLOT_KEEPALIVE_SECONDS` | TCP keepalive on the lock session. A pod that vanishes without closing its socket is reaped, and its slot freed, in roughly this plus 30s | `"20"` |
| `MD_INSTANCE_SLOT_WATCHDOG_SECONDS` | How often to re-check that the lock session still exists and take the slot back if it does not. The check is itself query activity, so it also holds off a server-side `idle_session_timeout`. `"0"` disables the watchdog | `"30"` |
| `MD_INSTANCE_SLOT_LOST_ACTION` | What to do when the slot is gone and another container now holds it: `restart` shuts the pod down so its replacement claims a slot it owns, `warn` keeps serving under the name. Either way `.instance_slot_lost` is written for a probe to test | `"restart"` |
| `MD_INSTANCE_SLOT_MAP_ALIAS` | Record the holding pod's name as the instance alias, so a slot seen in the MD Core UI can be traced back to its pod. Never overwrites an alias a user typed. Defaulted on by this chart; the container's own default is `"false"` | `"true"` |
| `deploy_with_core_db` | Enable or disable the local in-cluster PostgreSQL database | `true` |
| `persistance_enabled` |  | `true` |
| `storage_provisioner` |  | `"hostPath"` |
| `storage_name` |  | `"hostPath"` |
| `storage_node` |  | `"minikube"` |
| `hostPathPrefix` | If `deploy_with_core_db` is set to true, this is the absolute path on the node where to keep the database filesystem for persistance | `"mdcore-storage"` |
| `environment` | Deployment environment type, the default `generic` value will not configure or provision any additional resources in the cloud provider (like load balancers), other values: `aws_eks_fargate` | `"generic"` |
| `install_alb` | If set to true and `environment` is set to `aws_eks_fargate`, an ALB ingress controller will be installed | `true` |
| `eks_cluster_name` | Name of the EKS cluster, mandatory only if `environment` is set to `aws_eks_fargate` | `null` |
| `app_name` | Application name / namespace hint used by the installer | `"default"` |
| `core_ingress.host` | (optional block, not in default values) Hostname for the publicly accessible ingress; `<APP_NAMESPACE>` is replaced with the release namespace | `"<APP_NAMESPACE>-mdcore.k8s"` |
| `core_ingress.service` | Service name where the ingress should route to, this should be left unchanged | `"md-core"` |
| `core_ingress.port` | Port where the ingress should route to | `8008` |
| `core_ingress.class` | Ingress class name; set it when `exposure.mode` is `ingress` | `""` |
| `core_ingress.ingress_annotations` | Controller-specific ingress annotations | `null` |
| `exposure.mode` | Exposure selector: `none` \| `ingress` \| `gateway` \| `route` | `"none"` |
| `exposure.gateway.mode` | `dedicated` (Gateway + HTTPRoute) or `shared` (HTTPRoute only) | `"dedicated"` |
| `exposure.gateway.className` | GatewayClass name for dedicated mode | `"eg"` |
| `exposure.gateway.gatewayName` | Existing Gateway name for shared mode | `""` |
| `exposure.defaults.hostnames` | Hostnames for `gateway` mode (`<APP_NAMESPACE>` substituted) | see `values.yaml` |
| `exposure.defaults.tls.mode` | `None` \| `Terminate` \| `providerManaged` (`Passthrough` is rejected) | `"None"` |
| `exposure.defaults.tls.secret` | TLS Secret for `tls.mode: Terminate` | `"mdcore-tls"` |
| `exposure.defaults.tls.options` | Listener `tls.options` map; **required** for `tls.mode: providerManaged` | `{}` |
| `exposure.extraPolicies` | Raw YAML docs for implementation-specific policies (`gateway` mode); defaults to the Envoy ClientTrafficPolicy | see `values.yaml` |
| `statefulset.enabled` | Run md-core as a StatefulSet instead of a Deployment | `false` |
| `statefulset.volumeClaimTemplate.enabled` | Give each md-core replica its own PVC for `persistentDir` | `false` |
| `keda.enabled` | Enable KEDA autoscaling for the `md-core` Deployment | `false` |
| `keda.deployment` | Deployment name targeted by the KEDA `ScaledObject` | `"md-core"` |
| `keda.minReplicas` | Minimum number of `md-core` pods when KEDA is enabled | `1` |
| `keda.maxReplicas` | Maximum number of `md-core` pods when KEDA is enabled | `3` |
| `keda.url` | MD Core API endpoint polled by KEDA; if null, the chart uses the namespace-qualified service DNS name | `null` |
| `keda.availableSlotsValueLocation` | JSON path for available scan slots in the `/stat/nodes` response | `"statuses.0.scan_queue_details.available_slots"` |
| `keda.totalSlotsValueLocation` | JSON path for total scan slots in the `/stat/nodes` response | `"statuses.0.scan_queue_details.total_scan_queue"` |
| `keda.formula` | KEDA formula that converts raw slot counts to used-slot percentage | See `values.yaml` |
| `keda.targetValue` | Used-slot percentage that triggers scaling | `"80"` |
| `core_docker_repo` |  | `"opswat"` |
| `core_components.postgres-core.name` |  | `"postgres-core"` |
| `core_components.postgres-core.image` |  | `"postgres"` |
| `core_components.postgres-core.env` |  | `[{"name": "POSTGRES_PASSWORD", "valueFrom": {"secretKeyRef": {"name": "mdcore-postgres-cred", "key": "password"}}}, {"name": "POSTGRES_USER", "valueFrom": {"secretKeyRef": {"name": "mdcore-postgres-cred", "key": "user"}}}]` |
| `core_components.postgres-core.ports` |  | `[{"port": 5432}]` |
| `core_components.postgres-core.is_db` |  | `true` |
| `core_components.postgres-core.persistentDir` | Volume mount at postgres home dir; PGDATA (version-scoped subdir) lives under it | `"/var/lib/postgresql"` |
| `core_components.postgres-core.storage_name` | PVC name when not using hostPath | `"postgres-core"` |
| `core_components.md-core.persistentDir` | Mount path for MD Core file storage; set to `null` for stateless | `"/metadefendercore"` |
| `core_components.md-core.storage_name` | PVC name when not using hostPath | `"md-core-storage"` |
| `core_components.md-core.name` |  | `"md-core"` |
| `core_components.md-core.image` | Overrides the default docker image for the MD Core service, this value can be changed if you want to set a different version of MD Core | `"opswat/metadefendercore-debian:5.0.1"` |
| `core_components.md-core.replicas` | Sets the number of replicas if you want to have multiple MD Core instances | `1` |
| `core_components.md-core.env` |  | `[{"name": "MD_USER", "valueFrom": {"secretKeyRef": {"name": "mdcore-cred", "key": "user"}}}, {"name": "MD_PWD", "valueFrom": {"secretKeyRef": {"name": "mdcore-cred", "key": "password"}}}, {"name": "MD_INSTANCE_NAME", "valueFrom": {"fieldRef": {"fieldPath": "metadata.name"}}}, {"name": "APIKEY", "valueFrom": {"secretKeyRef": {"name": "mdcore-api-key", "key": "value"}}}, {"name": "LICENSE_KEY", "valueFrom": {"secretKeyRef": {"name": "mdcore-license-key", "key": "value"}}}, {"name": "DB_USER", "valueFrom": {"secretKeyRef": {"name": "mdcore-postgres-cred", "key": "user"}}}, {"name": "DB_PWD", "valueFrom": {"secretKeyRef": {"name": "mdcore-postgres-cred", "key": "password"}}}]` |
| `core_components.md-core.ports` |  | `[{"port": 8008}]` |
| `core_components.md-core.service_type` | Sets the service type for MD Core service (ClusterIP, NodePort, LoadBalancer) | `"ClusterIP"` |
| `core_components.md-core.extra_labels.aws-type` | If `aws-type` is set to `fargate`, the MD Core pod will be scheduled on an AWS Fargate virtual node (if a fargate profile is provisioned and configured) | `"fargate"` |
| `core_components.md-core.resources.requests.memory` | Minimum reserved memory | `"4Gi"` |
| `core_components.md-core.resources.requests.cpu` | Minimum reserved cpu | `"1.0"` |
| `core_components.md-core.resources.limits.memory` | Maximum memory limit | `"8Gi"` |
| `core_components.md-core.resources.limits.cpu` | Maximum cpu limit | `"1.0"` |
| `core_components.md-core.livenessProbe.httpGet.path` | Health check endpoint | `"/readyz"` |
| `core_components.md-core.livenessProbe.httpGet.port` | Health check port | `8008` |
| `core_components.md-core.livenessProbe.initialDelaySeconds` |  | `10` |
| `core_components.md-core.livenessProbe.periodSeconds` |  | `3` |
| `core_components.md-core.livenessProbe.timeoutSeconds` |  | `5` |
| `core_components.md-core.livenessProbe.failureThreshold` |  | `3` |
| `core_components.md-core.strategy.type` |  | `"RollingUpdate"` |
| `core_components.md-core.strategy.rollingUpdate.maxSurge` |  | `0` |
| `podAnnotations` |  | `{}` |
| `podSecurityContext` |  | `{}` |
| `securityContext` |  | `{}` |
| `nodeSelector` |  | `{}` |
| `tolerations` |  | `[]` |
| `affinity` |  | `{}` |



---
_Documentation generated by [Frigate](https://frigate.readthedocs.io)._

