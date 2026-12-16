MetaDefender Storage Security on OpenShift
===========

This guide is for OpenShift administrators and DevOps engineers who deploy MetaDefender Storage Security (MDSS) with the `metadefender_storage_security` Helm chart on Red Hat OpenShift or OKD. [mdss-openshift.yml](mdss-openshift.yml) is the reference values file it describes. For everything that is not specific to OpenShift (modules, upgrades, autoscaling, licensing), see [mdss-README.md](mdss-README.md).

- [Overview](#overview)
- [Prerequisites](#prerequisites)
- [Deploying the Helm chart](#deploying-the-helm-chart)
- [OpenShift configuration](#openshift-configuration)
- [Routes and Ingress](#routes-and-ingress)
- [Troubleshooting](#troubleshooting)

## Overview

One Helm release deploys every MDSS service as its own Deployment, plus PostgreSQL, RabbitMQ and Redis in the same project. The `smb` and `nfs` modules each add one more Deployment. Users reach MDSS through an OpenShift Route to `webclient`, which serves the web UI and forwards `/api` to `apigateway`.

Pass `mdss-openshift.yml` as the first values file and keep your own settings in a second one, so the reference file can be replaced as a whole when you upgrade. Compared with the chart's generic values, `mdss-openshift.yml`:

- gives every container a general security context: non-root, no privilege escalation, no Linux capabilities, the `RuntimeDefault` seccomp profile and a read-only root filesystem (see [Security context constraints](#security-context-constraints));
- gives the components that need something else their own settings, and runs only those that need a fixed user (PostgreSQL and the .NET SMB service) on a dedicated `mdss` service account;
- switches off two startup steps that need root: `EXPOSE_LOCALHOST_ENABLED: "false"` (it rewrites `/etc/hosts`) and `ROTATELOGS_ENABLED: "false"`, so process output goes to stdout instead of files under `/var/log/mdss`;
- points the webclient's nginx resolver at the OpenShift DNS Service, `dns-default.openshift-dns.svc.cluster.local`. The chart default, `kube-dns.kube-system`, does not exist on OpenShift;
- runs the in-cluster PostgreSQL without a volume (`persistance_enabled: false`), because the chart's own `hostPath` storage is not allowed on OpenShift (see [Persistent volumes](#persistent-volumes));
- exposes MDSS through a Route instead of an Ingress (see [Routes and Ingress](#routes-and-ingress)).

## Prerequisites

### Supported OpenShift versions

OpenShift Container Platform 4.11 or later, or OKD. 4.11 introduced the `restricted-v2` SCC that the general security context is written for.

### Security context constraints

OpenShift admits every pod under a Security Context Constraint (SCC) that the pod's service account may use. Pods on a project's `default` service account get `restricted-v2`. It assigns each pod a UID from the project's range, with group `0`, and rejects pods that ask for any other UID, for root, for capabilities or for host access.

**The general security context.** `mdss-openshift.yml` sets it for every container:

```yaml
securityContext:
  runAsNonRoot: true
  allowPrivilegeEscalation: false
  capabilities:
    drop: [ALL]
  seccompProfile:
    type: RuntimeDefault
  readOnlyRootFilesystem: true
```

| Setting | Purpose |
| --- | --- |
| `runAsNonRoot: true` | never run as UID 0 |
| `allowPrivilegeEscalation: false` | block setuid/setgid escalation |
| `capabilities.drop: [ALL]` | no Linux capabilities |
| `seccompProfile.type: RuntimeDefault` | the container runtime's default seccomp filter |
| `readOnlyRootFilesystem: true` | no writes to the image's filesystem |

`runAsUser` is deliberately not set. `restricted-v2` assigns the UID itself and rejects any other value, so a fixed `runAsUser: 1000` (as in [mdss-noroot-rofs.yml](mdss-noroot-rofs.yml) for other Kubernetes clusters) would need a broader SCC. The MDSS images run under whatever UID the project assigns.

With a read-only root filesystem, the chart mounts `emptyDir` volumes at `/tmp`, `/var/tmp` and `/app/logs`, the only places the services write to. The `/app/logs` volume is skipped when a component already mounts its own volume there.

**Components with their own settings.** A component's `securityContext` replaces the general one; it does not merge with it. Only the components that need a fixed user run on the `mdss` service account:

| Component | Service account / SCC | Runs as | Why |
| --- | --- | --- | --- |
| All other MDSS services: `discoveryservice`, `scanningservice`, `remediationsservice`, `storagesservice`, `workflowmanagerservice`, `jobdispatcher`, `loggingservice`, `notificationservice`, `configurationservice`, `identityservice`, `licensingservice`, `pgmigrations`, `nfsservice` | `default` / `restricted-v2` | the general context | |
| `webclient`, `apigateway` | `default` / `restricted-v2` | the general context, with the pod sysctl `net.ipv4.ip_unprivileged_port_start: "0"` | they listen on port 80, which a non-root process can only bind with that sysctl. `webclient` also gets `emptyDir` volumes for nginx's cache, `/var/run` and the web root its startup script fills |
| `redis` | `default` / `restricted-v2` | the general context | the chart runs it without persistence (`--save ""`, no append-only file), so it writes nothing to disk |
| `rabbitmq` | `default` / `restricted-v2` | the general context, but with a writable root filesystem | writes its data under `/var/lib/rabbitmq` |
| `postgres-mdss` | `mdss` | UID 999, with the container runtime's defaults otherwise | `initdb` must own its data directory, which the image creates for UID 999. The in-cluster database is meant for evaluation; for a hardened database, use an external PostgreSQL (see [Persistent volumes](#persistent-volumes)) |
| `smbservice` (`smb` module) | `mdss` / `privileged` | root, with `CAP_SYS_ADMIN` and SELinux type `spc_t` | it mounts shares with the kernel's CIFS client (see [SMB, NetApp and FIPS](#smb-netapp-and-fips)) |

`restricted-v2` allows the port sysctl, because Kubernetes counts it as a safe sysctl. If your cluster forbids it, run `webclient` and `apigateway` as root on the `mdss` service account instead:

```yaml
mdss_components:
  webclient:
    securityContext:
      runAsUser: 0
    customPodDefinitions:
      serviceAccountName: mdss
      securityContext: null
  apigateway:
    securityContext:
      runAsUser: 0
    customPodDefinitions:
      serviceAccountName: mdss
      securityContext: null
```

**Granting the SCC.** The `mdss` service account must be allowed to use the `privileged` SCC. The grant is not part of the Helm release and needs a cluster admin, once per project:

```console
oc create sa mdss -n <project>
oc adm policy add-scc-to-user privileged -z mdss -n <project>
```

The same as YAML, for **Import YAML** in the web console:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: mdss
  namespace: <project>
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: mdss-scc-privileged
  namespace: <project>
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: system:openshift:scc:privileged
subjects:
  - kind: ServiceAccount
    name: mdss
    namespace: <project>
```

**If `privileged` is not allowed.** Only the .NET SMB service needs `privileged`, for `CAP_SYS_ADMIN` and the SELinux type `spc_t`. PostgreSQL, the other component on the `mdss` service account, only needs a fixed user (UID 999), which the `anyuid` SCC allows: it is `restricted` with any UID and GID permitted. Where your security policy does not allow `privileged`, grant `anyuid` instead (in YAML, use the ClusterRole `system:openshift:scc:anyuid`):

```console
oc adm policy add-scc-to-user anyuid -z mdss -n <project>
```

`anyuid` cannot add capabilities or change the SELinux type, so it rejects the .NET SMB service. With the `smb` module, switch to the unprivileged SMB service (see [SMB, NetApp and FIPS](#smb-netapp-and-fips)).

**Checking the result.** To see which SCC admitted a pod:

```console
oc get pods -n <project> -o custom-columns='POD:.metadata.name,SCC:.metadata.annotations.openshift\.io/scc'
```

**Changing a component's security context.** Because a component's `securityContext` replaces the general one, give the complete context, and add the service account when the component needs a fixed user, for example root:

```yaml
mdss_components:
  <component>:
    securityContext:
      runAsUser: 0
    customPodDefinitions:
      serviceAccountName: mdss
```

**Trusting a private CA.** `update_ca: true` runs `update-ca-certificates` in a `postStart` hook, which needs root: under the general context the hook fails and the container restarts in a loop. Mount the CA certificate as a file in `/etc/ssl/certs` instead, which works without root:

```yaml
mdss_components:
  <component>:
    extraVolumes:
      private-ca:
        name: private-ca
        secret:
          secretName: <secret holding the CA certificate>
    extraVolumeMounts:
      - name: private-ca
        mountPath: /etc/ssl/certs/private-ca.crt
        subPath: ca.crt
```

### Service accounts and RBAC

The chart creates no service accounts or roles. The pods run on the project's `default` service account, and the components listed above on `mdss`, which you create before installing.

| Task | Who |
| --- | --- |
| Create the project and install, upgrade or uninstall the release | a user with the `admin` role on the project |
| Grant an SCC to the `mdss` service account | a cluster admin |
| Add OPSWAT's Helm repository to the project (`ProjectHelmChartRepository`) | a user allowed to create that resource in the project |
| Add it for all projects (`HelmChartRepository`) | a cluster admin |
| Read logs and exec into pods while troubleshooting | `edit` or `admin` on the project; `view` cannot exec |

### Persistent volumes

With `mdss-openshift.yml` as it is, the release needs no storage: PostgreSQL runs without a volume, and RabbitMQ and Redis only hold transient data. When the PostgreSQL pod is recreated, everything in the database is lost: configuration, storages, scan history and the license activation. Run it like that only to evaluate MDSS. There are two persistent options.

**An external PostgreSQL** (recommended for production). The chart then deploys no database and nothing in the release needs a persistent volume or the UID 999 exception:

```yaml
deploy_with_mdss_db: false
MDSS_DB_HOST: <host>
MDSS_DB_PORT: "5432"
MDSS_DB_USER: <user>
MDSS_DB_PASSWORD: <password>
MDSS_DB_NAME: MDSS
```

**The in-cluster PostgreSQL on a volume claim.** The chart's own persistence (`persistance_enabled: true`) uses `hostPath` or a node-local volume, which do not fit OpenShift. Create a `ReadWriteOnce` claim from one of your storage classes (`oc get storageclass`) instead, and mount it:

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: mdss-postgres-data
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: <storage class>
  resources:
    requests:
      storage: 50Gi
```

```yaml
mdss_components:
  postgres-mdss:
    env:
      - name: PGDATA
        value: /var/lib/postgresql/data/pgdata   # a subfolder: initdb refuses a volume root that contains lost+found
    extraVolumes:
      pgdata:
        name: pgdata
        persistentVolumeClaim:
          claimName: mdss-postgres-data
    extraVolumeMounts:
      - name: pgdata
        mountPath: /var/lib/postgresql/data
    customPodDefinitions:
      serviceAccountName: mdss
      securityContext:
        fsGroup: 999                   # the volume becomes writable for the postgres user
```

The claim is not part of the release, so the data survives `helm uninstall`. If PostgreSQL logs `Permission denied`, the storage class does not apply `fsGroup` (some NFS-based classes don't); use a block storage class, or start PostgreSQL as root once with `securityContext: {runAsUser: 0}`, so the image takes ownership of the volume itself before it switches to the `postgres` user. The chart's default PostgreSQL settings assume a large database host (`shared_buffers=16GB` and a 12 GiB memory request); see [Resource requests and limits](#resource-requests-and-limits).

**NFS exports (`nfs` module).** `restricted-v2` does not allow an inline `nfs:` volume such as the one in `mdss-nfs-example.yml`. Define the export as a PersistentVolume with a matching claim, and mount the claim into `nfsservice`:

```yaml
mdss_components:
  nfsservice:
    extraVolumes:
      nfs-share:
        name: nfs-share
        persistentVolumeClaim:
          claimName: nfs-share
    extraVolumeMounts:
      - name: nfs-share
        mountPath: /opt/mdss/nfs/share
```

In MDSS, the NFS storage's location is then the folder under `/opt/mdss/nfs`, here `share`. `nfsservice` runs as the project's UID with group `0`, so the export must let that user read the files, and write them if remediation moves or deletes files.

### Network policies

The chart creates no NetworkPolicies, and MDSS works in a project without any. If your projects isolate traffic by default, MDSS needs at least these: traffic between its own pods, and traffic from the OpenShift router to `webclient`:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
spec:
  podSelector: {}
  ingress:
    - from:
        - podSelector: {}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-from-openshift-ingress
spec:
  podSelector:
    matchLabels:
      app: webclient
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              policy-group.network.openshift.io/ingress: ""
```

Also allow the clients that reach MDSS from outside the project: the ONTAP Connector's address through a LoadBalancer Service (see [IP-only clients](#ip-only-clients)), and the KEDA operator's namespace to `rabbitmq` on port 5672 if you use queue-based autoscaling. MDSS opens outbound connections to MetaDefender Core, to the storages it scans and for license activation, so egress policies must allow those.

### Cluster resources, images and network

| What | Details |
| --- | --- |
| Capacity | With the chart's default requests, the release asks for about 24 CPU, 55 GiB of memory and 123 GiB of ephemeral storage across 18 pods (default modules). See [Resource requests and limits](#resource-requests-and-limits). |
| Tools | `oc` and `helm` 3.8 or later for the CLI install. The web console install needs only a browser. |
| Images | `opswat/mdss_*`, `opswat/mdp_*` and `opswat/mdintegrations_*` on Docker Hub, plus `postgres`, `rabbitmq` and `redis`. See [Images and registries](#images-and-registries). |
| Network | Outbound access for license activation, to MetaDefender Core and to the storages MDSS scans. If the cluster needs a proxy, set `HTTP_PROXY`, `HTTPS_PROXY` and `NO_PROXY` in `mdss-common-environment`. |
| SMB (`smb` module) | The `cifs` kernel module on the nodes, and a cluster without FIPS mode. See [SMB, NetApp and FIPS](#smb-netapp-and-fips). |

## Deploying the Helm chart

### Using the CLI

`oc` prepares the project and checks the result; `helm` installs the chart. OpenShift ships a supported `helm` binary under **?** > **Command Line Tools** in the web console.

**1. Project, service account and SCC:**

```console
oc new-project mdss
oc create sa mdss -n mdss
oc adm policy add-scc-to-user privileged -z mdss -n mdss       # cluster admin
```

**2. Helm repository and values file:**

```console
helm repo add mdk8s https://opswat.github.io/metadefender-k8s/
helm repo update mdk8s
helm search repo mdk8s/metadefender_storage_security --versions | head
curl -fLO https://raw.githubusercontent.com/OPSWAT/metadefender-k8s/main/helm_charts/mdss-openshift.yml
```

`mdss-openshift.yml` and the chart change together, so download the file again whenever you upgrade the chart. To install from a clone of this repository instead, use `./helm_charts/mdss` as the chart and `helm_charts/mdss-openshift.yml` as the file.

**3. Install.** Put your own settings in `my-values.yml` (see [Values files](#values-files)), or set single values with `--set`. Escape commas inside a `--set` value:

```console
helm install mdss mdk8s/metadefender_storage_security -n mdss --version <chart version> \
  -f mdss-openshift.yml -f my-values.yml \
  --set 'mdss-common-environment.ENABLED_MODULES=amazonsdk\,smb'
```

**4. Verify:**

```console
helm status mdss -n mdss
oc get pods -n mdss                                       # every pod Running and READY
for d in $(oc get deployment -n mdss -o name); do oc rollout status "$d" -n mdss --timeout=15m; done
oc get route mdss-route -n mdss -o jsonpath='{.spec.host}{"\n"}'
curl -s -o /dev/null -w '%{http_code}\n' -H 'tenant-slug: system' https://<route host>/api/health    # 200
```

The services start in order: `pgmigrations` first, then `licensingservice`, then the rest, which wait for them. Then open `https://<route host>`, create the administrator account and activate the license. To add MetaDefender Core that runs in the same cluster, use its Service address, for example `http://md-core.<core project>.svc.cluster.local:8008` for the `metadefender_core` chart; it stays inside the cluster and avoids the router's TLS and timeout.

**Upgrade** with the same values files and the new chart version. Read [Upgrading](mdss-README.md#upgrading) first for database migrations:

```console
helm repo update mdk8s
helm upgrade mdss mdk8s/metadefender_storage_security -n mdss --version <new chart version> -f mdss-openshift.yml -f my-values.yml
```

**Upgrading from an earlier `mdss-openshift.yml`.** Earlier versions of the file ran several components as root. Check your own values files before the upgrade:

- **PostgreSQL without a volume.** Whenever an upgrade recreates the PostgreSQL pod, for example for a new PostgreSQL image, all its data is lost. Move to an external database or a volume claim first (see [Persistent volumes](#persistent-volumes)), or export the MDSS configuration to import it again afterwards.
- **`update_ca: true`.** It now fails on `licensingservice`, `webclient`, `apigateway` and `redis`, which ran as root before: the new pods restart in a loop while the old ones keep running. Mount the CA certificate as a file instead (see "Trusting a private CA" under [Security context constraints](#security-context-constraints)).
- **Clusters that forbid sysctls.** The new `webclient` and `apigateway` pods are rejected while the old ones keep running. Use the root fallback for those two (see [Security context constraints](#security-context-constraints)).

**Uninstall.** `helm uninstall` keeps the `mdss-postgres-cred` and `onboarding-env` Secrets, so a reinstall reuses the credentials, and it does not remove the service account, its SCC grant or claims you created yourself:

```console
helm uninstall mdss -n mdss
oc delete secret mdss-postgres-cred onboarding-env -n mdss
oc adm policy remove-scc-from-user privileged -z mdss -n mdss
oc delete sa mdss -n mdss
```

Deactivate the MDSS license in the web UI first if you will not reinstall against the same database. Deleting the project removes everything at once: `oc delete project mdss`.

### Using the web console

1. **Service account and SCC (cluster admin).** In the project, open **Import YAML** (the **+** button in the console's top bar) and create the service account and RoleBinding shown in [Security context constraints](#security-context-constraints).
2. **Helm repository.** Add OPSWAT's repository to the project through **Import YAML**. To offer it in every project, a cluster admin can create a cluster-wide `HelmChartRepository` with the same `spec` instead:

   ```yaml
   apiVersion: helm.openshift.io/v1beta1
   kind: ProjectHelmChartRepository
   metadata:
     name: opswat
     namespace: <project>
   spec:
     connectionConfig:
       url: https://opswat.github.io/metadefender-k8s/
   ```

3. **Install.** In the Developer perspective, go to **+Add** > **Helm Chart**, select **metadefender_storage_security** and click **Create**. Enter the release name (`mdss`) and choose the chart version. In **YAML view**, replace the values with the content of `mdss-openshift.yml` plus your own settings; any value you leave out keeps the chart default. Click **Create**.

   Since OpenShift 4.19 the Developer perspective is off by default. A cluster admin turns it on under **Administration** > **Cluster Settings** > **Configuration** > **Console** (`operator.openshift.io`) > **Actions** > **Customize** > **General** > **Perspectives**.

4. **Verify.** The release appears on the **Helm** page, and its **Resources** tab lists what it created. In **Topology**, every Deployment's ring turns dark blue when its pods are running. The MDSS URL is the **Location** of `mdss-route` under **Networking** > **Routes**. Each pod's **Logs** tab shows its output.
5. **Upgrade, roll back or uninstall.** On the **Helm** page, the release's actions menu has **Upgrade** (choose the new chart version; keep the same values), **Rollback** and **Delete Helm Release**. Deleting the release leaves the same objects behind as `helm uninstall`.

## OpenShift configuration

### Values files

Keep `mdss-openshift.yml` unchanged and put your settings in a second file. Helm merges the two key by key, and lists are replaced as a whole. A typical `my-values.yml`:

```yaml
mdss-common-environment:
  ENABLED_MODULES: "amazonsdk,smb"

deploy_with_mdss_db: false
MDSS_DB_HOST: postgres.example.internal
MDSS_DB_USER: mdss
MDSS_DB_PASSWORD: <password>

mdss_route:
  host: mdss.apps.example.com

imagePullSecrets:
  - name: dockerhub
```

### External database

Use an external PostgreSQL for production; see [Persistent volumes](#persistent-volumes) for the values, and [Upgrading with an externally managed database](mdss-README.md#upgrading-with-an-externally-managed-database) for upgrades.

### Resource requests and limits

The chart sets requests and no limits. The requests are sized for a large deployment (about 24 CPU and 54 GiB of memory in total), so on most clusters you lower them per component:

```yaml
mdss_components:
  scanningservice:
    resources:
      requests: {cpu: 500m, memory: 1Gi, ephemeral-storage: 2Gi}
```

- Requests only decide where a pod is scheduled. Without limits, a pod can use more CPU and memory when the node has it.
- If the project has a `LimitRange` with default limits (`oc describe limitrange -n <project>`), every MDSS container gets those limits and may be OOM-killed under load. Set explicit, generous memory limits for `scanningservice`, `discoveryservice` and `remediationsservice` in that case.
- When you lower the PostgreSQL memory request, lower `shared_buffers` and `effective_cache_size` in `postgres-mdss.args` with it.
- To scale the processing services with the workload, use queue-based autoscaling; on OpenShift, KEDA comes as the Custom Metrics Autoscaler Operator. See [Horizontal Pod Autoscaling](mdss-README.md#horizontal-pod-autoscaling).

### Logging and monitoring

The services write their logs to stdout, in the form `[<time>] [<level>] <service>: <message>`:

```console
oc logs deploy/scanningservice -n mdss
oc logs deploy/scanningservice -n mdss --previous          # the container before its last restart
```

In the web console, a pod's **Logs** tab shows the same. If the cluster runs Red Hat OpenShift Logging, it collects these logs like those of any other application; no MDSS-specific configuration is needed.

Each service also keeps a copy under `/app/logs` (an `emptyDir`, rotated daily, at most 10 files), which survives container restarts but not the pod. The licensing service writes it under `/tmp/app/logs`:

```console
oc exec deploy/scanningservice -n mdss -- cat /app/logs/log.txt
```

OpenShift's platform monitoring shows CPU, memory and network use of every MDSS pod under **Observe** > **Dashboards**, or on a pod's **Metrics** tab, without any setup. The chart creates no `ServiceMonitor`.

### Images and registries

Anonymous pulls from Docker Hub are rate-limited per source IP, and all nodes behind one NAT share that IP. To pull with a Docker Hub account:

```console
oc create secret docker-registry dockerhub -n <project> --docker-server=docker.io --docker-username=<user> --docker-password=<access token>
```

```yaml
imagePullSecrets:
  - name: dockerhub
```

On a disconnected cluster, or to pull from your own registry, mirror the images first. To list them: `helm template mdss mdk8s/metadefender_storage_security -f mdss-openshift.yml -f my-values.yml | grep 'image:' | sort -u`. Then either:

- set `mdss_docker_repo: <registry>/<path>` for the OPSWAT images, and `mdss_components.<name>.image` for `postgres-mdss`, `rabbitmq` and `redis`, which take a full image name; or
- leave the values as they are and redirect the pulls with an `ImageTagMirrorSet` for `docker.io`.

### SMB, NetApp and FIPS

With the `smb` module, the chart deploys the .NET SMB service (`mdintegrations_smbservice_linux`), which mounts each share with the kernel's CIFS client. On OpenShift it needs:

- **Root, `CAP_SYS_ADMIN` and the SELinux type `spc_t`.** SELinux denies a CIFS mount to an ordinary container (`container_t`), even as root with `CAP_SYS_ADMIN`. `mdss-openshift.yml` sets all three, and the `privileged` SCC on the `mdss` service account allows them.
- **The `cifs` kernel module on the nodes.** Check with `oc debug node/<node> -- chroot /host modinfo cifs`.
- **A share account that may sign in with NTLMv2.** The service does not use Kerberos.
- **SMB encryption, if the server requires it:**

  ```yaml
  mdss_components:
    smbservice:
      env:
        - name: SMBSERVICE_SMB_SEAL
          value: "true"
  ```

An SELinux block and a wrong password both surface as an authentication failure (errno 13). To tell them apart, check the node: a logon the server rejected shows `SessSetup = -13` in `oc debug node/<node> -- chroot /host dmesg`, and an SELinux block leaves `avc: denied { mount }` in `/var/log/audit/audit.log`.

On FIPS-enabled clusters, the kernel's CIFS client cannot use NTLM, so this service cannot sign in. Use the unprivileged SMB service there, and wherever the `mdss` service account does not get `privileged`. It runs with the general security context on the `default` service account; `mdss-openshift.yml` contains it, commented out:

```yaml
mdss_components:
  smbservice:
    image: mdintegrations_smbservice
    securityContext: null              # null removes the settings above, so the general context applies
    customPodDefinitions: null
```

For NetApp ONTAP, the SVM grants access to the `ONTAP_ADMIN$` share only to the addresses in its Vscan scanner pool. Pods leave the cluster with their node's IP, so add the IP of every worker. Alternatively, assign the project an EgressIP (OVN-Kubernetes) and add only that address.

## Routes and Ingress

### Routes

The chart creates the Route from `templates/route-template.yml` when `mdss_route.enabled` is `true`. `mdss_route` is absent from the chart's default values, so the template is inert on other clusters and the Route API does not need to exist there. `mdss-openshift.yml` enables it:

```yaml
mdss_route:
  enabled: true
  name: mdss-route
  service: webclient
  port: 80
  host: ""                             # empty -> OpenShift generates the hostname
  annotations:
    haproxy.router.openshift.io/timeout: 1800s
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
```

- **One Route.** It points at `webclient`, which serves the web UI and forwards `/api` to `apigateway`, so one Route covers both.
- **Hostname.** With `host` left empty, OpenShift generates `<route name>-<project>.apps.<cluster domain>`, which keeps the file portable across clusters. Set `host` for a fixed hostname; the `<APP_NAMESPACE>` placeholder is replaced with the release namespace.
- **Timeout.** The router ends a request after 30 s by default. The annotation raises that to the 1800 s that the webclient's nginx allows for PDF report downloads (`/api/report/download/`): the report is built in full before its first byte is sent. nginx still ends every other request after 60 s.

**TLS.** TLS terminates at the router (`edge`) with the router's default certificate, and plain HTTP is redirected to HTTPS. To serve your own certificate, add it under `tls`:

```yaml
mdss_route:
  host: mdss.example.com
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
    certificate: |
      -----BEGIN CERTIFICATE-----
      ...
    key: |
      -----BEGIN PRIVATE KEY-----
      ...
    caCertificate: |                   # the issuing CA chain, if needed
      -----BEGIN CERTIFICATE-----
      ...
```

To create the Route by hand instead (with `mdss_route.enabled: false`):

```console
oc create route edge mdss-route --service=webclient --port=80 --insecure-policy=Redirect -n <project>
oc annotate route mdss-route haproxy.router.openshift.io/timeout=1800s -n <project>
```

### Ingress

OpenShift also accepts a Kubernetes Ingress and turns it into a Route that the Ingress owns, so you change the Ingress, never the generated Route. Use the chart's Ingress only when your tooling requires Ingress objects, or when another ingress controller serves the cluster, and turn the Route off then, so MDSS is not exposed twice. The chart always sets the `kubernetes.io/ingress.class` annotation, and OpenShift's router only picks up the `openshift-default` class. The Ingress's annotations are copied to the generated Route, so the router annotations work here too:

```yaml
mdss_route:
  enabled: false
mdss_ingress:
  enabled: true
  host: mdss.apps.<cluster domain>
  class: openshift-default
  spec_className: true
  ingress_annotations:
    route.openshift.io/termination: edge
    haproxy.router.openshift.io/timeout: 1800s
```

`route.openshift.io/termination` takes `edge`, `reencrypt` or `passthrough`; with `edge`, the router's default certificate is used. To serve your own certificate, create a TLS Secret and set `mdss_ingress.tls: true` and `mdss_ingress.secret: <secret name>`.

### Load balancing

- The router spreads requests across the `webclient` pods and, for an `edge` Route, keeps each browser on one pod with a cookie (`haproxy.router.openshift.io/disable_cookies: "true"` turns that off).
- The `apigateway` Service uses client-IP affinity, so each `webclient` pod sends its API calls to one `apigateway` pod.
- With more than one `apigateway` pod, live dashboard updates reach only the browsers connected through the pod that received them. With more than one `identityservice` pod, single sign-on sessions live in one pod's memory. Test both before scaling those two services out.

### IP-only clients

The router chooses the backend by hostname, so a client that can only be given an IP address cannot use the Route. The NetApp ONTAP Connector is one: its `config.ini` takes an IPv4 address. Put a `LoadBalancer` Service in front of `webclient` for it. On-premises clusters get LoadBalancer addresses from MetalLB (the MetalLB Operator, with an `IPAddressPool` and an `L2Advertisement`):

```yaml
apiVersion: v1
kind: Service
metadata:
  name: mdss-connector-lb
spec:
  type: LoadBalancer
  selector:
    app: webclient
  ports:
    - name: http
      port: 80
      targetPort: 80
```

`oc get svc mdss-connector-lb -n <project>` shows the address under `EXTERNAL-IP`. Use it as `IP=` in the connector's `config.ini`, with `Port=80`. Without MetalLB, use `type: NodePort` and point the connector at a worker's IP and the node port; that worker then becomes a single point of failure.

## Troubleshooting

### Common issues

| Symptom | Cause and fix |
| --- | --- |
| A Deployment has no pods; `oc get events -n <project>` shows `unable to validate against any security context constraint` | The pod asks for a user or capability its service account may not use. The `mdss` service account or its SCC grant is missing, or a component with a fixed user is not on `serviceAccountName: mdss`. |
| A pod crash-loops and its log shows `Read-only file system` | The component writes outside `/tmp`, `/var/tmp` and `/app/logs`. Mount an `emptyDir` at that path with `extraVolumes` and `extraVolumeMounts`, or give the component its own `securityContext` without `readOnlyRootFilesystem`, and report it to OPSWAT. |
| A service exits with `Permission denied` under `/var/log/mdss` | `ROTATELOGS_ENABLED` is not `"false"`. |
| `CreateContainerConfigError`: `container has runAsNonRoot and image will run as root` | The file was used on a cluster that does not assign UIDs. On other Kubernetes clusters, use `mdss-noroot-rofs.yml`. |
| The UI loads, but every API call fails with 502 | The webclient's nginx cannot resolve `apigateway`: `webclient_nginx.resolver` must be `dns-default.openshift-dns.svc.cluster.local`. |
| Long requests end with 504 after 30 s | The Route has no `haproxy.router.openshift.io/timeout` annotation. |
| A large PDF report download ends with 504 | The Route's `haproxy.router.openshift.io/timeout` is below `1800s`. |
| PostgreSQL logs `Permission denied` on its volume | The storage class does not apply `fsGroup`; see [Persistent volumes](#persistent-volumes). |
| SMB storages report an authentication failure | See [SMB, NetApp and FIPS](#smb-netapp-and-fips) to tell an SELinux block from a rejected logon. |

### Log analysis

- **Start with the pods that others wait for.** Most services wait for `licensingservice`, which waits for `pgmigrations` and `rabbitmq`. While they wait, their log shows `wait-for-it.sh: waiting ... for <service>:<port>`. If many pods are stuck like that, look at `pgmigrations` and `licensingservice` first.
- **Find errors:** `oc logs deploy/<service> -n <project> | grep -E '\[(Error|Fatal)\]'`.

### Debugging tools

| Command | Use |
| --- | --- |
| `oc get pods -n <project> -o wide` | pod status, restarts and nodes |
| `oc describe pod <pod> -n <project>` | events, probe failures, the admitting SCC (`openshift.io/scc` annotation), the effective security context |
| `oc get events -n <project> --sort-by=.lastTimestamp` | recent events, including SCC rejections of pods that were never created |
| `oc logs <pod> -n <project> [--previous] [-c <container>]` | container output |
| `oc rsh <pod>` or `oc exec <pod> -- <command>` | a shell or a command inside a running container |
| `oc debug deploy/<name> -n <project>` | a copy of a pod, with a shell instead of the service, under the same SCC |
| `oc debug node/<node>` | a shell on a node (cluster admin), for kernel modules, `dmesg` and the audit log |

For OPSWAT support, the [support package script](../troubleshooting/README.md) collects the logs and configuration of the project into one archive.
