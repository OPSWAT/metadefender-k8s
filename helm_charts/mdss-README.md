
MetaDefender Storage Security
===========

This is a Helm chart for deploying MetaDefender Storage Security (https://docs.opswat.com/mdss/installation/kubernetes-deployment) in a Kubernetes cluster

This chart can deploy the following depending on the provided values:
- All MDSS services in separate pods 
- A PostgreSQL database instance pre-configured to be used by MDSS

In addition to the chart, we also provide a number of values files for specific scenarios:
- mdss-aws-eks-values.yml - for deploying in an AWS environment using Amazon EKS
- mdss-azure-aks-values.yml - for deploying in an Azure environment using AKS
- mdss-openshift.yml - for deploying on Red Hat OpenShift (see [OpenShift deployment](#openshift-deployment))

## Installation

### From source
MDSS can be installed directly from the source code, here's an example using the generic values:
```console
git clone https://github.com/OPSWAT/metadefender-k8s.git metadefender
cd metadefender/helm_carts
helm install my_mdss ./mdss
```

### From the GitHub helm repo
The installation can also be done using the helm repo which is updated on each release:
```console
helm repo add mdk8s https://opswat.github.io/metadefender-k8s/
helm repo update mdk8s
helm install my_mdss mdk8s/metadefender_storage_security
```

### Flexible deployment
By default, the helm chart enables the following storage units: `azureblob,amazonsdk,nfs`. Set `ENABLED_MODULES` to the storage types you need; only `nfs` and `smb` deploy an additional pod. For example, to enable Azure, AWS and GCP:
```
ENABLED_MODULES: azureblob,azurefiles,amazonsdk,googlecloud
```
Currently supported modules:

`azureblob,amazonsdk,googlecloud,alibabacloud,azurefiles,smb,box,graph,sftp,nfs,mft,ftp,oraclesdk`

`smb` deploys the SMB sidecar (`smbservice`),it runs as root with `CAP_SYS_ADMIN` and an unconfined AppArmor profile, so the namespace must admit privileged pods and the nodes need the `cifs` kernel module. On SELinux-enforcing nodes (OpenShift, RHEL with CRI-O) it also needs the SELinux type `spc_t`, which `mdss-openshift.yml` sets. EKS Fargate and GKE Autopilot do not allow this, and on FIPS-enabled nodes the kernel cannot use NTLM. Where it is not possible, switch to the unprivileged SMB sidecar (the `mdss-noroot-rofs.yml` example does, and `mdss-openshift.yml` has it as a commented alternative):
```
mdss_components:
  smbservice:
    image: mdintegrations_smbservice
    securityContext: null
```

### OpenShift deployment

For Red Hat OpenShift and OKD, use [mdss-openshift.yml](mdss-openshift.yml) and follow [mdss-openshift-README.md](mdss-openshift-README.md). It covers the prerequisites (SCCs, service accounts, storage, network policies), installing with `oc` and `helm` or from the web console, OpenShift-specific configuration, Routes and Ingress, and troubleshooting. In short:

```console
oc new-project mdss
oc create sa mdss -n mdss
oc adm policy add-scc-to-user privileged -z mdss -n mdss       # cluster admin
helm install mdss mdk8s/metadefender_storage_security -n mdss -f mdss-openshift.yml
oc get route mdss-route -n mdss
```

### Exposing MDSS with the Gateway API
`mdss_ingress` is unchanged and keeps working. As an alternative (or next to it) the chart can create Gateway API resources from `templates/gateway-template.yml`, only when `mdss_gateway.enabled` is `true`. `mdss_gateway` is absent from the default values, so existing deployments render exactly as before and the Gateway API CRDs are not needed unless you enable it. `mdss-gateway-example.yml` shows both modes.

Prerequisites: Kubernetes 1.26+, the Gateway API CRDs (standard channel, `v1`) and a Gateway controller (NGINX Gateway Fabric, Istio, Envoy Gateway, a cloud-managed gateway, ...).

- **Shared Gateway** (the platform team owns the Gateway): set `mdss_gateway.parentRefs`; the chart renders only the `HTTPRoute`. Set `mdss_gateway.referenceGrant.enabled`, `fromNamespace` and `secret` (all required, so the grant exposes only that one Secret) if the Gateway's listener uses a TLS Secret that lives in the MDSS namespace.
- **Self-contained Gateway**: set `mdss_gateway.gateway.create: true` and `gateway.className`; the chart renders a `Gateway` with one listener for `host` plus the `HTTPRoute`. `gateway.tls: true` adds an HTTPS listener terminating TLS with `gateway.secret` (default `mdss-tls`, as for the Ingress).

Mapping from `mdss_ingress`: `host` -> `hostnames`, `service`/`port` -> `backendRefs`, the `/` Prefix path -> a `/` `PathPrefix` match, `tls`/`secret` -> listener `certificateRefs`, `class` -> `gateway.className`. The `ingress.kubernetes.io/rewrite-target: /` annotation has no equivalent and is not needed, since the route forwards `/` unchanged. Controller-specific `ingress_annotations` have no portable equivalent: use `mdss_gateway.annotations`, `gateway.annotations` or `filters` for what your controller supports.

### Post-quantum cryptography

**Tokens.** MDSS signs its access and refresh tokens with ML-DSA-87, as the Linux and Windows installs do. `JWT_SIGNING_ALGORITHM` in `mdss-common-environment` takes `ML-DSA-87`, `ML-DSA-65`, `PS384` or `PS256`. Changing it, and upgrading from a chart that did not set it, replaces the signing key at the next start: users log in again, API keys keep working. `POST_QUANTUM_ENFORCED: "true"` refuses any classical fallback for tokens. A `helm upgrade` that changes either value restarts `identityservice`, and one that changes the webclient's nginx config restarts `webclient`; no other pod is restarted. Token signing and header sizes concern only those two: the gateway and the other services need no restart for them.

**Header sizes.** An ML-DSA-87 token is about 8 KB and travels as several cookies. The webclient's nginx is sized for it (16 KB header buffers). A proxy in front of the webclient needs the same room, or login and token refresh fail with 400, 431 or 502:

- **ingress-nginx**: the chart sets `nginx.ingress.kubernetes.io/proxy-buffer-size: "16k"` and `proxy-busy-buffers-size: "32k"` on its Ingress (to override, set both in `mdss_ingress.ingress_annotations`: nginx refuses a busy size under the buffer size, and some controller versions default it to 8k). The request side is set in the controller's ConfigMap, which you own: `large-client-header-buffers: "4 16k"`.
- **Other ingress controllers, Gateways and load balancers**: allow at least 16 KB per request header and for the response headers. Layer 4 load balancers (an AWS NLB, a `LoadBalancer` Service) and the OpenShift router's defaults need no change.

**TLS key exchange.** MDSS serves HTTP inside the cluster; TLS ends at your ingress, load balancer or Route, so that component decides whether browsers get a hybrid post-quantum key exchange (X25519MLKEM768, TLS 1.3):

| Edge | Setting |
|---|---|
| AWS EKS | [mdss-aws-eks-values.yml](mdss-aws-eks-values.yml): a Network Load Balancer with an ACM certificate and the security policy `ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09`. AWS's post-quantum policies are opt-in, on NLB and ALB alike. |
| Google GKE | A Google Cloud external Application Load Balancer (`mdss_ingress.class: gce`, or the Gateway API) with a certificate: Google's load balancers negotiate X25519MLKEM768 by default with clients that offer it. An SSL policy can turn it off (`postQuantumKeyExchange: DEFERRED`): leave that setting at its default. |
| Azure AKS | Azure Front Door (Standard or Premium) in front of the cluster: its default key exchange policy (`Standard`) negotiates X25519MLKEM768 with TLS 1.3 clients; the `Enhanced` policy drops that group. Only the client to Front Door connection gets the hybrid exchange. Azure Application Gateway has no key exchange setting and no documented hybrid group: with it, or without Front Door, terminate TLS in the cluster behind an Azure Load Balancer (layer 4), as in the next row. |
| ingress-nginx, or another in-cluster proxy | The proxy must be built with OpenSSL 3.5 or later, which offers X25519MLKEM768 by default with TLS 1.3. With ingress-nginx, keep TLS 1.3 in `ssl-protocols`, and if you set `ssl-ecdh-curve`, list the group first: `X25519MLKEM768:X25519:secp256r1:secp384r1`. |
| OpenShift Route | The router ends TLS (`edge` or `reencrypt`): the cluster's TLS security profile must allow TLS 1.3, and the hybrid group is available when the router's OpenSSL provides it, which depends on the OpenShift version. Check with the command below. |

To check an endpoint, use Chrome's DevTools (Privacy and security: the connection shows the key exchange group, `X25519MLKEM768` for Chrome), or an OpenSSL 3.5+ client offering only the hybrid groups:

```console
openssl s_client -connect mdss.example.com:443 -groups X25519MLKEM768:SecP256r1MLKEM768:SecP384r1MLKEM1024 </dev/null 2>/dev/null | grep 'Negotiated TLS1.3 group'
```

The line names the group the endpoint chose, for example `Negotiated TLS1.3 group: X25519MLKEM768`. `<NULL>`, or no line, means the endpoint accepted none of the three hybrid groups. An endpoint can offer a hybrid group other than the one browsers use (Azure Front Door's `Enhanced` policy has `SecP256r1MLKEM768` only): to test for one group, offer it alone.

## Upgrading
The helm upgrade command can be used to upgrade the mdss services using the latest helm chart:
```
helm upgrade my_mdss <path_to_chart>
```

### General recommendations

Before performing any upgrade, review the following best practices:

- **Back up the database**: Always take a full backup of your PostgreSQL database before upgrading. For in-cluster deployments this means snapshotting the persistent volume; for externally managed databases use the provider's native backup/snapshot mechanism. Keep the backup until the new version has been validated in production.
- **Read the release notes**: Check for any breaking changes or required configuration updates in the target release before upgrading.
- **Removed storage provisioners**: a release that keeps the bundled PostgreSQL on `no-provisioner`, `minikube-hostpath` or `efs.csi.aws.com` needs the steps in [Releases that used no-provisioner, minikube-hostpath or efs.csi.aws.com](#releases-that-used-no-provisioner-minikube-hostpath-or-efscsiawscom) before `helm upgrade`.
- **New image names from 4.7.0**: the MetaDefender Storage Security images are `opswat/mdss_*` and `opswat/mdp_*`, no longer `opswat/mdcloudservices_*`. If you pull from your own registry (`mdss_docker_repo`) or set `mdss_components.<name>.image` yourself, copy the new images there first. To list them: `helm template my_mdss <path_to_chart> -f my-values.yml | grep 'image:' | sort -u`.
- **Components removed in 4.7.0**: `mongodb` and `mongomigrations` are no longer part of the chart. Remove them from `mdss_components` in your values before `helm upgrade`; otherwise the upgrade stops with an error that names them.
- **New token signature from 4.7.2**: access and refresh tokens are signed with ML-DSA-87, and the tokens are larger. See [Post-quantum cryptography](#post-quantum-cryptography).
  - Users log in again once after the upgrade. API keys keep working.
  - If an ingress controller, HTTP proxy or HTTP load balancer is in front of the webclient, allow at least 16 KB for request and response headers before the upgrade. Otherwise login fails with 400, 431 or 502.
- **EKS example changed in 4.7.2**: `mdss-aws-eks-values.yml` now ends TLS on the load balancer and listens on port 443 only. If you use it, set the ARN of your ACM certificate before `helm upgrade`, and open the web interface over `https://`.
- **Auto onboarding**: the onboarding Job is meant for the first install. Set `auto_onboarding: false` before `helm upgrade`: Kubernetes cannot change an existing Job, so the upgrade fails while it is `true`. With `false`, Helm removes the finished Job and keeps the `onboarding-env` secret with the user's credentials.
- **Blue-green deployment**: For production environments where rollback safety is critical, consider a blue-green upgrade strategy:
  1. Clone your existing PostgreSQL database to a separate instance (e.g. a snapshot-restored replica or a managed DB clone).
  2. Deploy the new chart version into a separate namespace (e.g. `mdss-green`), pointing it at the cloned database:
     ```
     helm install my_mdss_green <path_to_new_chart> --namespace mdss-green \
       --set POSTGRESQL_URL="<connection_string_to_cloned_db>"
     ```
  3. Validate functionality of the new deployment against the cloned data without affecting production traffic.
  4. Switch ingress or DNS to the new namespace once satisfied, at a moment when no scan or remediation is running.
  5. If issues arise, revert by routing traffic back to the original namespace — the original database remains untouched.
  6. Decommission the old deployment and cloned database after a suitable validation period.

### Database upgrades
**This step is not required when using an external, managed database**

The helm chart is configured by default to use the latest compatible version of PostgreSQL. Before upgrading an existing deployment with a persistent in-cluster database, make sure the database version matches the version required by the corresponding release:
 - MDSS (latest) - PostgreSQL 17

#### Upgrading from MongoDB (versions prior to v4.0.0)

This chart no longer carries the MongoDB to PostgreSQL migration. A deployment that still runs on MongoDB (MDSS 3.x) must first be upgraded to MDSS 4.6.1 with the 4.6.1 version of this chart, the last release that contains the migration, following the [Upgrade Guide to PostgreSQL](https://www.opswat.com/docs/mdss/upgrade/upgrade-guide-to-postgresql), and only then to this version.

#### Schema migrations
Database schema migrations are handled automatically by the `pgmigrations` pod, which runs as an init step before any other MDSS containers start up. No manual migration steps are required — ensure the `pgmigrations` pod completes successfully before troubleshooting other service startup issues.

#### Upgrading with an externally managed database
When using an external (managed) database, the database itself holds all persistent state, so the release can be removed and recreated without losing anything. `helm upgrade` works here as well, but a **clean reinstall is recommended**, and the more so the older the current version and the larger the database: the schema migrations cover every version in between and run over all existing data, so they take longer and a failed or interrupted migration is harder to recover from the more versions and data they span. A clean reinstall guarantees that no service of the previous version touches the database while the migrations run and that every service starts only once the schema is at the new version:
```
helm delete my_mdss
helm install my_mdss <path_to_chart>
```
Take a backup first in either case, see [General recommendations](#general-recommendations).

### Upgrading third-party services
The chart deploys PostgreSQL, RabbitMQ and Redis from the upstream images and pins their tags in `values.yaml` (currently `postgres:17`, `rabbitmq:4.3.6-alpine`, `redis:8.10.2-alpine`). The chart releases move these tags along with the MDSS release, so upgrading the chart upgrades them as well; the same tags can be set in the values to upgrade one of them independently.

- **RabbitMQ and Redis** hold transient data only (queued work, cache). Changing the image tag and running `helm upgrade` is enough. They roll with `maxSurge: 0` (see [Deployment strategy](#deployment-strategy)), so the component is unavailable for the few seconds the pod is replaced; the MDSS services reconnect once it is back and work in progress is retried. Do this when no scan is running.
- **PostgreSQL** (in-cluster): a new minor version (e.g. `17.x`) is just an image tag change. A new major version (e.g. `17` → `18`) is **not**: the data directory format is tied to the major version and the new image refuses to start on the old directory. Take a backup, dump the database with the old version and restore it into the new one (or run `pg_upgrade`), then point the chart at the new image. Do not change the major version together with an MDSS upgrade.
- **Externally managed services**: upgrade them with the provider's own procedure (managed database/cache/broker maintenance or version upgrade), with a backup or snapshot first for the database. Nothing changes in the MDSS release; the services reconnect after the provider-side restart. Schedule the maintenance when no scan is running, and keep the versions within those the chart deploys by default.

## Operational Notes
The entire deployment can be customized by overwriting the chart's default configuration values. Here are a few point to look out for when changing these values:
- By default, a PostgreSQL 17 database is deployed alongside the MDSS deployment
- In a production environment it's recommended to use an external service for the database and set `deploy_with_mdss_db` to false in order to not deploy an in-cluster database
- The in-cluster database gets a memory-backed `/dev/shm` of up to 1 GiB (`mdss_components.postgres-mdss.shm_size`), where PostgreSQL's parallel queries allocate shared memory. With the container runtime's 64 MB default they can fail with `could not resize shared memory segment ... No space left on device`. The volume takes memory only as it fills, and that memory counts toward the pod's memory limit when one is set. A `/dev/shm` mount of your own in `extraVolumeMounts` takes its place
- When using an external database, prefer a clean reinstall (`helm delete` / `helm install`) over `helm upgrade` for version upgrades, especially from an old version or with a large database: the database holds all persistent state, and a clean install runs the schema migrations without any service of the previous version touching the database (see [Upgrading](#upgrading))
- PDF report downloads (`/api/report/download/`) can take minutes: the report is built in full before its first byte is sent, and the webclient's nginx waits up to 1800 s for it (60 s for every other request). An ingress controller or load balancer in front of `webclient` has its own timeout, and a large report ends with 504 when that one is shorter. Raise it to 1800 s, for example `nginx.ingress.kubernetes.io/proxy-read-timeout: "1800"` under `mdss_ingress.ingress_annotations` for ingress-nginx, the idle timeout of an AWS load balancer, or `timeoutSec` in a GKE BackendConfig. On OpenShift, see [mdss-openshift-README.md](mdss-openshift-README.md#routes)
- By default, when accessing the MDSS web interface for the first time, the user onboarding process is presented and the initial credentials must be set. To skip this and have a preconfigured user and an initial setup, the following values can be set:
```yaml
# Auto onboarding settings
auto_onboarding: true                  # If set to true, it will deploy a container that will do the initial setup automatically if correct values are provided
mdss_import_config: null                # Content of config file to be imported by the onboarding container
ONBOARDING_USER_NAME: null              # User name of user that will be created by onboarding container (defaults to admin if left unset)
ONBOARDING_PASSWORD: null               # Password of user that will be created by onboarding container (randomly generated if left unset, can be retrieved from the "onboarding-env" secret)
ONBOARDING_EMAIL: null                  # Email of user that will be created by onboarding container
ONBOARDING_FULL_NAME: null              # Full name of user that will be created by onboarding container
```


## Resiliency and cloud-native behavior

### Horizontal Pod Autoscaling

Two autoscaling modes are available and can be combined: CPU/memory based (built into Kubernetes, needs metrics-server) and queue based (needs [KEDA](https://keda.sh)). Both are disabled by default.

The databases, RabbitMQ, Redis and the migration pods are single instance by design and are never autoscaled (`hpa.enabled: false` is set on them in the chart). All other services can run several replicas of the same version.

#### CPU / memory based

```yaml
hpa:
  enabled: true
  minReplicas: 2
  maxReplicas: 3
  cpuTargetUtilization: 85
  memoryTargetUtilization: null   # optional, percent of the memory request
  behavior: {}                    # optional autoscaling/v2 scaleUp/scaleDown policies
```

The values apply to every service and can be overridden per component, e.g. `mdss_components.webclient.hpa.maxReplicas: 5`, or `mdss_components.apigateway.hpa.enabled: false` to keep a service at a fixed size. Utilization targets are relative to the container's resource requests, so keep `resources.requests` set (the chart defaults do).

#### Queue based (recommended for the processing services)

CPU is a poor signal for MDSS: discovery, scanning and remediations spend most of their time waiting on storages and MetaDefender Core, so a large backlog can build up while CPU stays low. The services exchange work through RabbitMQ queues, so the number of messages waiting in those queues is the direct measure of pending work.

With KEDA installed in the cluster (`helm install keda kedacore/keda -n keda --create-namespace`, or the *Custom Metrics Autoscaler* operator on OpenShift), enable it with:

```yaml
keda:
  enabled: true
  minReplicaCount: 1
  maxReplicaCount: 5
  queueLength: 100      # target ready messages per replica, evaluated per queue
  cooldownPeriod: 300
  behavior: {}          # optional autoscaling/v2 behavior for the HPA KEDA creates
```

The chart then creates a `ScaledObject` for every component that lists `keda.queues`, plus a `TriggerAuthentication` and a Secret holding the AMQP connection string (built from `RABBITMQ_HOST`/`RABBITMQ_PORT`/`RABBITMQ_DEFAULT_USER`/`RABBITMQ_DEFAULT_PASS`; set `keda.existingSecret` to use your own Secret with the full `amqp://` URI under the key `host`). KEDA talks AMQP on port 5672, so the RabbitMQ management plugin is not required. A component scaled by KEDA gets no CPU HPA, since KEDA manages the HPA for it.

Every work queue exists in three priorities (`_High`, `_Medium`, `_Low`); each one is a separate trigger and the service is scaled to whatever the busiest queue requires. The chart ships these defaults:

| Service | Queues (each `_High`, `_Medium`, `_Low`) |
|---|---|
| scanningservice | `scanning.object_ready_for_scan.v2_queue`, `object_ready_for_scan_queue`, `object_scan_instance_result_queue` |
| discoveryservice | `start_discovery_queue`, `request_object_download_queue`, `event_based_discovery_queue`, `folder_discovery_queue` |
| remediationsservice | `object_scanned_queue`, `object_not_scanned_queue` |

Each component can override any of the settings above, including the queue list:

```yaml
mdss_components:
  scanningservice:
    keda:
      maxReplicaCount: 10
      queueLength: 200
```

Notes:
- Scanning throughput is ultimately bound by the MetaDefender Core instances behind it. Scaling scanningservice beyond what Core can absorb only moves the backlog; scale Core as well (see the MD Core chart).
- The queue depth of a service can be watched directly with `kubectl exec deploy/rabbitmq -- rabbitmqctl list_queues name messages consumers`, which helps to choose `queueLength` for a given workload.
- Clusters that already run Prometheus can alternatively scrape RabbitMQ's built-in Prometheus endpoint (port 15692) and expose `rabbitmq_queue_messages_ready` to the HPA through prometheus-adapter; KEDA is the simpler setup.

### Deployment strategy

Every Deployment gets a rolling update strategy by default:

```yaml
deploymentStrategy:
  type: RollingUpdate
  rollingUpdate:
    maxSurge: 1
    maxUnavailable: 0
```

A new pod is started and must be running before an old one is stopped, so restarts, configuration changes and scaling do not interrupt a service.

The `webclient` serves a startup page that shows the database migration and the services while they start, and the console once the whole stack has started. Its probes check the webclient pod only:

- **Readiness:** ready while nginx has a page to serve, the startup page or the console, and answers for it. The Ingress sends traffic to a new webclient pod a few seconds after it starts, also during a migration that takes hours, so an upgrade replaces the old version's console with the startup page at once. An nginx that stops answering leaves the Service within about 15 seconds.
- **Liveness:** nginx answers a static file itself, without the API gateway or the database, every 20 seconds; after 3 failures the container is restarted. A long migration or a stopped service never restarts the webclient.
- **Stopping:** a stopping webclient pod keeps serving for 10 seconds (`preStop`), because the Ingress controller still sends it requests for a few seconds after it has left the Service. Its grace period is 15 seconds.

So `helm upgrade --wait` and `kubectl rollout status deploy/webclient` return once the pods have started, not when MetaDefender Storage Security is usable. To wait for that, follow the startup page, or read its status file until `state` is `ready`:

```
curl -s http://<ingress-host>/deployment-status/startup.json
```

The internal services start, stop and scale independently and are not probed individually.

The databases, RabbitMQ, Redis and the migration pods override this with `maxSurge: 0` / `maxUnavailable: 1`: the old pod is stopped before its replacement is created, so two copies are never started side by side (without it, Kubernetes' default would start a second PostgreSQL on the same data directory while the first is still running). The replacement can be created while the old pod is still shutting down; PostgreSQL's data directory lock keeps a second instance from using the data until the first has exited. Any component can set its own `strategy`, e.g. `strategy: {type: Recreate}`, which also waits for the old pod to be fully gone. Set `Recreate` at install time: switching an existing Deployment from `RollingUpdate` to `Recreate` is rejected on upgrade by Helm 4 (server-side apply cannot remove the `rollingUpdate` defaults the API server filled in).

The rolling strategy keeps a single version available through restarts, configuration changes and scaling. It does **not** make a version upgrade zero-downtime: running two different MDSS versions side by side is not supported, during an in-place `helm upgrade` to a new version each service rolls independently while the schema migrations run, and the application is unavailable for the duration of the migrations and the restart of the services. The only no-downtime upgrade path is the blue-green procedure in [Upgrading](#upgrading): a second deployment in another namespace or cluster, switched over once ready and when no scan is running. For an in-place version upgrade follow the recommendations in [Upgrading](#upgrading) (clean reinstall with an external database), or at least upgrade with

```
helm upgrade my_mdss <path_to_chart> \
  --set deploymentStrategy.rollingUpdate.maxSurge=0 \
  --set deploymentStrategy.rollingUpdate.maxUnavailable=100%
```

so every service stops all of its old pods before starting new ones and never serves requests from two versions at once.

When an HPA or KEDA manages a component, the chart leaves `replicas` out of its Deployment, so a `helm upgrade` never resets or conflicts with the autoscaler's replica count.

### Statelessness

All MDSS services are stateless: configuration comes from the ConfigMaps and Secrets rendered by the chart, and all persistent state (configuration, scan results, license activation) lives in the PostgreSQL database. RabbitMQ and Redis only hold transient data. This is what allows the services to be scaled, rescheduled and replaced freely.

The only volume the chart creates by default is the in-cluster database's data directory (RabbitMQ can keep its queues on one as well, see [Persistent storage for the bundled RabbitMQ](#persistent-storage-for-the-bundled-rabbitmq)). With an external database (`deploy_with_mdss_db: false`) nothing in the deployment needs persistent storage. `persistance_enabled: false` removes the volumes entirely, making the in-cluster database ephemeral as well (useful for tests; its data is lost when the pod is recreated). Services write their logs to the container filesystem (or only to stdout with `ROTATELOGS_ENABLED: "false"`), so collect logs from stdout in the cluster.

### Persistent storage for the bundled PostgreSQL

The PostgreSQL pod deployed with the chart (`postgres-mdss`, enabled by `deploy_with_mdss_db: true`) is the only component with a volume: its data directory `/var/lib/postgresql/data`. Ready-to-use values are in [mdss-persistent-postgres-example.yml](mdss-persistent-postgres-example.yml).

| Values | Where the data lives | Survives pod restart | Survives node loss |
|---|---|---|---|
| `storage_provisioner: hostPath` (default) | `/<hostPathPrefix>/postgres-mdss` on the node | yes | no |
| `pvc.enabled: true` | a PersistentVolumeClaim the chart creates, from any StorageClass | yes | depends on the StorageClass (yes for network disks such as EBS, Azure Disk, GCE PD) |
| `pvc.existingClaim: <name>` | a PersistentVolumeClaim you created | yes | depends on the volume |
| `persistance_enabled: false` | nowhere, the database is lost whenever the pod is recreated | no | no |

The `pvc` values:

| Key | Default | Meaning |
|---|---|---|
| `pvc.enabled` | `false` | Create a PVC and mount it instead of the hostPath folder |
| `pvc.name` | `postgres-mdss-data` | Name of the PVC; the Deployment mounts the same name |
| `pvc.existingClaim` | `""` | Mount this existing PVC and create none (`pvc.enabled` is not needed) |
| `pvc.storageClassName` | `""` | StorageClass of the PVC; empty uses the cluster's default StorageClass |
| `pvc.accessModes` | `[ReadWriteOnce]` | PostgreSQL runs as a single pod, so `ReadWriteOnce` is enough |
| `pvc.size` | `20Gi` | Requested size |

- On a PVC the data directory is mounted with the subPath `postgres-mdss`, so the data is in the `postgres-mdss` folder of the volume.
- `helm uninstall` deletes the PVC the chart created, and most dynamic StorageClasses delete the disk with it. To keep the database across an uninstall, create the PVC yourself and set `pvc.existingClaim`: the chart never deletes it.
- Do not switch between hostPath and a PVC on an existing release: the data stays in the old location and the new pod starts with an empty database. Back up first, as described in [Upgrading](#upgrading).
- When PostgreSQL sits on its own disk, also set `GUARDRAILS_PG_DISK_SIZE_BYTES` (and, if needed, `GUARDRAILS_DISK_MONITOR_PATH`) so the disk guardrails watch it.

```bash
helm install my_mdss mdk8s/metadefender_storage_security -f mdss-persistent-postgres-example.yml
```

#### Releases that used `no-provisioner`, `minikube-hostpath` or `efs.csi.aws.com`

These `storage_provisioner` values were removed. `helm upgrade` with one of them stops with an error before it changes anything. Releases on `hostPath` are not affected.

The data of such a release is in the `postgres-mdss` folder of the PVC its PostgreSQL pod mounts, the same layout the chart uses now. Charts up to 4.6.1 mount a PVC named `<storage_name>`, which you created yourself; the PVC the chart created, `<storage_name>-pvc`, is not the one the pod uses there. To keep the data:

1. Back up the database.
2. Read the name of the PVC the pod mounts:
   ```bash
   kubectl -n <namespace> get deploy postgres-mdss -o jsonpath='{.spec.template.spec.volumes[?(@.name=="postgres-mdss")].persistentVolumeClaim.claimName}'
   ```
3. Tell Helm not to delete the objects the old chart created, which the new chart no longer renders:
   ```bash
   kubectl -n <namespace> annotate pvc <storage_name>-pvc helm.sh/resource-policy=keep
   kubectl annotate pv <namespace>-<storage_name>-pv helm.sh/resource-policy=keep   # no-provisioner and efs.csi.aws.com only
   kubectl annotate storageclass <namespace>-<storage_name> helm.sh/resource-policy=keep
   ```
4. Upgrade with `storage_provisioner: hostPath` (or remove the value) and `pvc.existingClaim` set to the name from step 2. Drop `storage_name`, `storage_node` and `EfsVolumeHandle`.

After the upgrade these objects are no longer part of the release, so `helm uninstall` leaves them; delete them by hand when they are no longer needed.

### Persistent storage for the bundled RabbitMQ

By default the RabbitMQ pod deployed with the chart (`rabbitmq`) keeps its queues, and the messages waiting in them, in the pod. Whenever the pod is recreated, for example by a node drain, an eviction, an out-of-memory kill or an upgrade that changes RabbitMQ, the work waiting in the queues is lost, such as files queued for scanning.

With a data folder, RabbitMQ keeps its queues and their messages in `/<hostPathPrefix>/rabbitmq` on the node, and starts with them again when the pod comes back, so that work is still processed. Messages sent while RabbitMQ is down are not in the folder. Everything else (configuration, scan results, license activation) stays in PostgreSQL either way: the folder holds only work in progress, so losing it loses only that work.

#### Before you turn it on

- RabbitMQ has to start as root, as it does by default. With a non-root `securityContext` it cannot write to the folder and stops with `Failed to create cookie file '/var/lib/rabbitmq/.erlang.cookie': eacces`.
- The namespace has to allow hostPath volumes. Pod Security `restricted` and OpenShift's `restricted-v2` do not; keep the default there.
- The folder is on the node the pod runs on. When Kubernetes moves RabbitMQ to another node, it starts with that node's folder: empty, so the queued work is lost as without the folder, or with the queues it left there the last time it ran on that node, whose messages are then processed again. On a cluster with several nodes the folder therefore keeps queued work only while RabbitMQ stays on its node.
- On EKS Fargate, which cannot mount a folder on the node, RabbitMQ has to run on a regular node: remove its Fargate label.
- The folder is used also when PostgreSQL is on a PVC (`pvc.enabled` or `pvc.existingClaim`).

#### Turn it on

```yaml
mdss_components:
  rabbitmq:
    persistentDir: /var/lib/rabbitmq
    extra_labels: null                  # EKS Fargate only: removes the Fargate label
```

Apply it with `helm upgrade` when no scan is running: RabbitMQ restarts once, and the work queued at that moment is lost one last time. From then on its log shows `data dir : /var/lib/rabbitmq/mnesia/rabbit@localhost`, and after each restart `Recovering <n> queues`:

```bash
kubectl -n <namespace> logs deploy/rabbitmq | grep -E 'data dir|Recovering'
```

#### While it is on

- `helm upgrade` keeps the folder. The services take care of the queues of the previous version when they start; there is nothing to clean up by hand.
- RabbitMQ creates its user from `RABBITMQ_DEFAULT_USER` and `RABBITMQ_DEFAULT_PASS` only when it starts with an empty folder. To change them later, start RabbitMQ empty (below) with the new values.
- After RabbitMQ has moved to another node, delete the folder on the node it left (`sudo rm -rf /<hostPathPrefix>/rabbitmq`), so a later move back does not bring that old queued work back.
- `helm uninstall` does not delete the folder. Before installing again with a new database, delete it (`sudo rm -rf /<hostPathPrefix>/rabbitmq` on its node), so the new installation does not receive the old one's queued work.

#### Start RabbitMQ empty, or turn the folder off

To start RabbitMQ empty, stop it, delete the folder on its node, and start it again. Only the queued work is lost; the services reconnect on their own.

```bash
kubectl -n <namespace> scale deploy/rabbitmq --replicas=0
sudo rm -rf /<hostPathPrefix>/rabbitmq          # on the node RabbitMQ ran on
kubectl -n <namespace> scale deploy/rabbitmq --replicas=1
```

To turn the folder off, remove `persistentDir` from your values (or set `persistance_enabled: false`) and run `helm upgrade`. The folder stays on the node; delete it by hand.

### Non-root user and read-only root filesystem

[mdss-noroot-rofs.yml](mdss-noroot-rofs.yml) runs every MDSS service as UID 1000 with a read-only root filesystem, no privilege escalation and the RuntimeDefault seccomp profile. The chart mounts emptyDir volumes at `/tmp`, `/var/tmp` and `/app/logs` for any component with `readOnlyRootFilesystem: true` (`/app/logs` only when the component does not mount its own volume there).

The upstream PostgreSQL, RabbitMQ and Redis images are opted out with `securityContext: {}`. Note it has to be `{}` and not `null`: Helm drops keys set to `null`, and the component would silently inherit the global security context again. For a fully non-root deployment use an external database and non-root variants of RabbitMQ and Redis.

```
helm install my_mdss <path_to_chart> -f mdss-noroot-rofs.yml
```

For OpenShift, use `mdss-openshift.yml` instead; see [OpenShift deployment](#openshift-deployment).

### Licensing

The license is activated once per deployment, not per pod. The activation is stored in the MDSS database and shared by all replicas of all services, so:

| Scenario | License impact |
|---|---|
| Scaling a service out or in (manually, HPA or KEDA) | None: new replicas use the existing activation, removed replicas release nothing |
| Pod restart, rescheduling, node failure | None |
| Rolling update / `helm upgrade` on the same database | None: the activation survives in the database |
| Reinstall (`helm delete` / `helm install`) pointing at the same database | None: the activation is picked up from the database |
| New deployment with a new or empty database | The license must be activated again for that deployment |
| Decommissioning a deployment | Deactivate the license from MDSS before deleting the deployment and its database, so the activation is released |

Unlike MetaDefender Core, where every instance activates and deactivates its own license, no per-replica activation or deactivation automation is needed for MDSS.
