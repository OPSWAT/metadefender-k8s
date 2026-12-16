
Metadefender ICAP Server
===========

This is a Helm chart for deploying MetaDefender ICAP (https://www.opswat.com/products/metadefender/icap) in a Kubernetes cluster

This chart can deploy the following depending on the provided values:
- One or more MD ICAP Server instances 

## Installation

### 1. From source
MD ICAP Server can be installed directly from the source code, here's an example using the generic values:
```console
git clone https://github.com/OPSWAT/metadefender-k8s.git metadefender
cd metadefender/helm_charts
helm install my-mdicap ./icap
```

### 2. From the latest release
The installation can also be done using the latest release from github:
```console
helm install my-mdicap <MDICAP_RELEASE_URL>.tgz 
```

## Operational Notes
The entire deployment can be customized by overwriting the chart's default configuration values. Here are a few point to look out for when changing these values:
- Sensitive values (like credentials and keys) are saved in the Kubernetes cluster as secrets and are not deleted when the chart is removed and they can be reused for future deployments
- Credentials that are not explicitly set (passwords and the api key) and do not already exist as k8s secrets will be randomly generated, if they are set, the respective k8s secret will be updated or created if it doesn't exist
- **The license key value is mandatory**, if it's left unset or if it's invalid, the MD ICAP Server instance will report as "unhealthy" and it will be restarted
- The configured license should have a sufficient number of activations for all pod running MD ICAP Server, each pod counts as 1 activation. Terminating pods will also deactivate the respective MD ICAP Server instance.

### Storage and stateless design

| Component | Persistent data | Default mount |
| --------- | ----------------- | ------------- |
| `md-icapsrv` | None with the default `database.db_type: remote`: settings, users, workflows, history and audit data are in PostgreSQL | No volume |
| `postgres-mdicapsrv` | PostgreSQL database | `/var/lib/postgresql/data` (use external DB in production) |

- **Default (`storage_configs.enabled: false`)**: No PVC. The database is on the container filesystem of the `postgres-mdicapsrv` pod and **does not survive a recreate of that pod**.
- **PVC mode**: Set `storage_configs.enabled` to `true` and `storage_configs.storageClassName` to an existing StorageClass. The chart creates the PVC `<storageClassName>-pvc` and mounts it in the PostgreSQL pod; the PVC is kept on `helm uninstall`. Enabling it with `helm upgrade` on a release that already runs without a PVC starts an **empty database** on the PVC, because the chart does not move the existing data: back up PostgreSQL first (`pg_dump`), and restore it into the new pod before MD ICAP Server is used again.
- **Stateless MD ICAP Server**: This is the default. The MD ICAP Server pods need no volume; `icap_container_persistent` is only for `database.db_type: local`.
- **External database only**: Set `postgres_mdicapsrv.enabled: false` and point `icap_components.md_icapsrv.database.db_host` at your managed PostgreSQL service.

## Configuration

The following table lists the configurable parameters of the Metadefender ICAP chart and their default values.

| Parameter                | Description             | Default        |
| ------------------------ | ----------------------- | -------------- |
| `ACCEPT_EULA` | Set the ACCEPT_EULA variable to any value to confirm your acceptance of the End-User Licensing Agreement. | `"false"` |
| `mdicapsrv_user` | Initial admin user for the MD ICAP Server web interface | `"admin"` |
| `mdicapsrv_password` | Initial admin password for the MD ICAP Server web interface, if not set it will be randomly generated | `null` |
| `activation_server` | URL to the OPSWAT activation server, this value should not be changed | `"activation.dl.opswat.com"` |
| `mdicapsrv_api_key` | 36 character API key used for the MD ICAP Server REST API, if not set it will be randomly generated | `null` |
| `mdicapsrv_license_key` | A valid license key, **this value is mandatory** | `"<SET_LICENSE_KEY_HERE>"` |
| `db_user` | PostgreSQL database username  | `"postgres"` |
| `db_password` | PostgreSQL database password, if not set it will be randomly generated | `"postgres"` |
| `olms.enabled` | Enable active license with the Opswat License Manager Server | `"false"` |
| `olms.olms_host_url` | URL to Opswat License Manager Server | `"olms.<name-space>"` |
| `olms.olms_token` | URL to Opswat License Manager Server | `"olms.<name-space>"` |
| `olms.olms_rest_port` | Default REST port for the Opswat License Manager Server | `"8040"` |
| `olms.olms_socket_port` | Default Socket port for the Opswat License Manager Server | `"3316"` |
| `olms.olms_rule` | Default rule for active license on the Opswat License Manager Server | `"Default_Rule"` |
| `olms.olms_comment` | Set the comment for the Opswat License Manager Server | `""` |
| `olms.olms_use_proxy` | Use the proxy for the Opswat License Manager Server | `"false"` |
| `olms.olms_proxy_server` | The proxy server host for the Opswat License Manager Server | `""` |
| `olms.olms_proxy_port` | The proxy server port for the Opswat License Manager Server | `""` |
| `olms.olms_proxy_username` | The proxy username support for authenticate | `""` |
| `olms.olms_proxy_password` | The proxy password support for authenticate | `""` |
| `olms.olms_proxy_type` | The proxy type support for the Opswat License Manager Server | `""` |
| `proxy.enabled` | Set the value to `true` to use the proxy feature | `"false"` |
| `proxy.http_proxy` | This environment variable defines the proxy server to be used for HTTP requests | `""` |
| `proxy.https_proxy` | This environment variable specifies the proxy server for HTTPS requests | `""` |
| `proxy.no_proxy` | The no_proxy environment variable specifies a comma-separated list of domain names or IP addresses that should be excluded from proxying | `"localhost"` |
| `icap_ingress.host` | Hostname for the publicly accessible ingress, the `<APP_NAME>` string will be replaced with the `app_name` value | `"<APP_NAME>-mdicapsrv.k8s"` |
| `icap_ingress.service` | Service name where the ingress should route to, this should be left unchanged | `"md-icapsrv"` |
| `icap_ingress.rest_port` | Port where the ingress should route to | `8048` |
| `icap_ingress.enabled` | Enable or disable the ingress creation | `false` |
| `icap_ingress.class` | Sets the ingress class | `"nginx"` |
| `postgres_mdicapsrv.enabled` | Set to false to not create postgresql server  | `true` |
| `postgres_mdicapsrv.name` | Name of the Postgres instance | `"postgres-mdicapsrv"` |
| `postgres_mdicapsrv.image` | Default image repository for postgres instance | `"postgres:16.16-bookworm"` |
| `postgres_mdicapsrv.env.name` | List of envs <ul><li>`POSTGRES_PASSWORD: ` This environment variable is required for you to use the PostgreSQL image. It must not be empty or undefined. This environment variable sets the superuser password for PostgreSQL</li><li>`POSTGRES_USER: ` This variable will create the specified user with superuser power and a database with the same name. If it is not specified, then the default user of postgres will be used</li></ul>  | `"postgres"` |
| `icap_docker_repo` | Name of MD ICAP Server image repository | `"opswat"` |
| `storage_configs.enabled` | Create a PersistentVolumeClaim and store the data of the bundled PostgreSQL on it, see [Storage and stateless design](#storage-and-stateless-design) | `false` |
| `storage_configs.accessModes` | Access modes of the PVC | `["ReadWriteOnce"]` |
| `storage_configs.resources.requests.storage` | Size of the PVC | `"5Gi"` |
| `storage_configs.storageClassName` | Name of an existing StorageClass of the cluster. The PVC is named `<storageClassName>-pvc` | `"default"` |
| `icap_container_persistent` | Also mount the `storage_configs` PVC in the MD ICAP Server pods at `/opt/mdicapsrv/icap_data/var/lib/mdicapsrv`. Only needed with `database.db_type: local` | `false` |
| `extra_storage_configs` | Extra PVC manifests to create, used with `icap_components.md_icapsrv.extraVolumes` and `extraVolumeMounts`. With the other default values the extra volumes are mounted in the MD ICAP Server pods only when `storage_configs.enabled` is also `true` | `null` |
| `healthcheck.enabled` | The config allow expose API health check for feature health check on Kubernetes | `"true"` |
| `licensing_cleanup.enabled` | Enable licensing cleanup for activation-key licensing (see [Licensing automation](#licensing-automation)). Sets `LICENSING_CLEANUP` in the `mdicapsrv-env` ConfigMap and creates the `custom_secret` Secret, the Role and the RoleBinding it needs | `true` |
| `cleanup_db.enabled` | Enable create cron job for clean up database of the instance is inactive. The job handles only this release's database (`db_name` in shared mode, or in standalone mode with `CUSTOMIZE_DB_NAME=true` in `icap_components.md_icapsrv.env`). An instance counts as running while a pod in the release namespace runs it, so enable it only when every MD ICAP Server that uses the database runs in that namespace | `"false"` |
| `cleanup_db.schedule` | Field to include a timezone; for example: CRON_TZ=UTC * * * * * or TZ=UTC * * * * *. | `"0 */12 * * *"` |
| `cleanup_db.successfulJobsHistoryLimit` | The field specify how many completed jobs should be kept | `"1"` |
| `cleanup_db.failedJobsHistoryLimit` | The field specify how many failed jobs should be kept  | `"1"` |
| `cleanup_db.image` | Image that runs the cleanup script. `psycopg2-binary` is installed with `pip` unless the image has `psycopg2` already, so use such an image when the cluster has no Internet access | `"python:3.12"` |
| `cleanup_db.range` | Minutes an instance must have no pod in the namespace before its data is removed | `120` |
| `cleanup_db.drop_empty_database` | Also drop the database once every instance in it is cleaned and no session is connected. Dropping it removes shared settings such as users and SSO | `false` |
| `cleanup_db.storage.claimName` | PVC that holds MD ICAP Server's `STORAGE_PATH`. When set, the folder of a cleaned instance is removed too | `""` |
| `cleanup_db.storage.subPath` | Sub path of `STORAGE_PATH` in that PVC | `""` |
| `cleanup_db.securityContext` | Container securityContext of the cleanup job | non-root 1000, no privilege escalation, `RuntimeDefault` seccomp |
| `icap_components.md_icapsrv.initContainers.name` |  | `"check-db-ready"` |
| `icap_components.md_icapsrv.initContainers.image` |  | `"postgres:16.16-bookworm"` |
| `icap_components.md_icapsrv.initContainers.envFrom.configMapRef.name` | The name of the config map reference with MD ICAP Server | `"mdicapsrv-env"` |
| `icap_components.md_icapsrv.initContainers.command` | The command line for check postgresql server ready for connection | `['sh', '-c', 'until pg_isready -h $DB_HOST -p $DB_PORT; do echo waiting for database; sleep 2; done;']` |
| `icap_components.md_icapsrv.name` | Name of MD ICAP Server image | `"md-icapsrv"` |
| `icap_components.md_icapsrv.image` | This value always get the image latest in the repository. Overrides the default docker image for the MD ICAP Server service, this value can be changed if you want to set a different version of MD ICAP Server (ex: opswat/metadefendericapsrv-debian:4.13.0). | `"opswat/metadefendericapsrv-debian"` |
| `icap_components.md_icapsrv.env` | The system environments for MD ICAP Server | `[{"name":"MD_USER","valueFrom":{"secretKeyRef":{"name":"mdicapsrv-cred","key":"user"}}},{"name":"MD_PWD","valueFrom":{"secretKeyRef":{"name":"mdicapsrv-cred","key":"password"}}},{"name":"APIKEY","valueFrom":{"secretKeyRef":{"name":"mdicapsrv-api-key","key":"value"}}},{"name":"LICENSE_KEY","valueFrom":{"secretKeyRef":{"name":"mdicapsrv-license-key","key":"value"}}},{"name":"POSTGRES_PASSWORD","valueFrom":{"secretKeyRef":{"name":"mdicapsrv-postgres-cred","key":"password"}}},{"name":"POSTGRES_USER","valueFrom":{"secretKeyRef":{"name":"mdicapsrv-postgres-cred","key":"user"}}}]` |
| `icap_components.md_icapsrv.data_retention.config_history` | Set the time of the data retention config history | `"168"` |
| `icap_components.md_icapsrv.data_retention.processing_history` | Set the time of the data retention processing history | `"168"` |
| `icap_components.md_icapsrv.import_configuration.enabled` | Enable import config from file. <br> **Notes:** The mdicapsrv-import-configuration ConfigMap will create if you put the import config file on the `files/<icap_components.md_icapsrv.import_configuration.importConfigMapSubPath>` when install chart.| `"false"` |
| `icap_components.md_icapsrv.import_configuration.targets` | List of import target <ul><li>`all`: Importall configuration, including auditlog, email, filemod, global, history, nginx, password-policy, schema, servers, session, and user-management.</li><li>`user`: Import configuration, including user-management</li><li>`settings`: Import configuration, including auditlog, email, filemod, global, history, nginx, password-policy, schema, servers, and session</li></ul> **Note:** The `all`, `user` target will override HTTPS_CERT_PATH, ICAPS_CERT_PATH, MD_USER, MD_PWD, MD_EMAIL only use it if you know what are you doing. |
| `icap_components.md_icapsrv.import_configuration.importConfigMap` | The name of the ConfigMap contains import config file <br> (This can export from [Import/Export configuration](https://docs.opswat.com/mdicap/operating/import-export-configuration)) | `"mdicapsrv-import-configuration"` |
| `icap_components.md_icapsrv.import_configuration.importConfigPath` |  | `"/opt/opswat"` |
| `icap_components.md_icapsrv.import_configuration.importConfigMapSubPath` | The key in the ConfigMap has the value containing the import config file | `"settings_export_package.zip"` |
| `icap_components.md_icapsrv.import_configuration.importConfigFilePass` | Password for unzip file import config file. **If you use the JSON file, you can let it empty** | `""` |
| `icap_components.md_icapsrv.nginx_support.enabled` | Enable config NGINX Communication | `"false"` |
| `icap_components.md_icapsrv.tls.https.enabled` | Enable HTTPS | `"false"` |
| `icap_components.md_icapsrv.tls.https.certSecret` | The name of the Secret contains certificate | `"mdicapsrv-https-tls-cert"` |
| `icap_components.md_icapsrv.tls.https.certSecretSubPath` | The key in the Secret has the value containing the certificate | `"mdicapsrv-https.crt"` |
| `icap_components.md_icapsrv.tls.https.certKeySecret` | The name of the Secret contains certificate private key | `"mdicapsrv-https-tls-cert-key"` |
| `icap_components.md_icapsrv.tls.https.certKeySecretSubPath` | The key in the Secret has the value containing the certificate private key | `"mdicapsrv-https.key"` |
| `icap_components.md_icapsrv.tls.https.mountPath` | MD ICAP Server container will mount HTTPS certificate to the path | `"/https_cert"` |
| `icap_components.md_icapsrv.tls.icaps.enabled` | Enable ICAPS | `"false"` |
| `icap_components.md_icapsrv.tls.icaps.certSecret` | The name of the Secret contains certificate | `"mdicapsrv-icaps-tls-cert"` |
| `icap_components.md_icapsrv.tls.icaps.certSecretSubPath` | The key in the Secret has the value containing the certificate | `"mdicapsrv-icaps.crt` |
| `icap_components.md_icapsrv.tls.icaps.certKeySecret` | The name of the Secret contains certificate private key | `"mdicapsrv-icaps-tls-cert-key"` |
| `icap_components.md_icapsrv.tls.icaps.certKeySecretSubPath` | The key in the Secret has the value containing the certificate private key | `"mdicapsrv-icaps.key"` |
| `icap_components.md_icapsrv.tls.icaps.mountPath` | MD ICAP Server container will mount ICAPS certificate to the path | `"/icaps_cert"` |
| `icap_components.md_icapsrv.tls.nginxs.enabled` | Enable NGINXS Communication | `"false"` |
| `icap_components.md_icapsrv.tls.nginxs.certSecret` | The name of the Secret contains certificate | `"mdicapsrv-nginxs-tls-cert"` |
| `icap_components.md_icapsrv.tls.nginxs.certSecretSubPath` | The key in the Secret has the value containing the certificate | `"mdicapsrv-nginxs.crt"` |
| `icap_components.md_icapsrv.tls.nginxs.certKeySecret` | The name of the Secret contains certificate private key | `"mdicapsrv-nginxs-tls-cert-key"` |
| `icap_components.md_icapsrv.tls.nginxs.certKeySecretSubPath` | The key in the Secret has the value containing the certificate private key | `"mdicapsrv-nginxs.key"` |
| `icap_components.md_icapsrv.tls.nginxs.mountPath` |MD ICAP Server container will mount NGINX Communication certificate to the path | `"/nginxs_cert"` |
| `icap_components.md_icapsrv.ports.rest` | Default REST port for the MD ICAP Server service | `"8048"` |
| `icap_components.md_icapsrv.trustCertificate.enabled` | Enable mount certificate to MD ICAP Server and trust it | `"true"` |
| `icap_components.md_icapsrv.trustCertificate.mountPath` | Set the path for mount certificate server to the container | `"/trust_certs"` |
| `icap_components.md_icapsrv.trustCertificate.configs.certSecret` | Set the name of the secret contains certificate | `"mdicapsrv-trust-server-cert"` |
| `icap_components.md_icapsrv.trustCertificate.configs.certSecretSubPath` | Set the key of the secret contains certificate | `"mdicapsrv-trust.crt"` |
| `icap_components.md_icapsrv.ports.icap` | Default ICAP port for the MD ICAP Server service | `"1344"` |
| `icap_components.md_icapsrv.ports.icaps` | Default ICAPS port for the MD ICAP Server service | `"11344"` |
| `icap_components.md_icapsrv.ports.nginx` | Default NGINX communication port | `"8043"` |
| `icap_components.md_icapsrv.ports.nginxs` | Default NGINX secured communication port | `"8443"` |
| `icap_components.md_icapsrv.database.db_mode` | Database mode | `"4"` |
| `icap_components.md_icapsrv.database.db_type` | Database type | `"remote"` |
| `icap_components.md_icapsrv.database.db_host` | Hostname / entrypoint of the database, this value should be changed any if using an external database service | `"postgres-mdicapsrv"` |
| `icap_components.md_icapsrv.database.db_port` | Port for the PostgreSQL Database | `"5432"` |
| `icap_components.md_icapsrv.service_type` | Sets the service type for MD ICAP Server service (ClusterIP, NodePort, LoadBalancer) | `"ClusterIP"` |
| `icap_components.md_icapsrv.extra_labels.aws-type` | If `aws-type` is set to `fargate`, the MD ICAP Server pod will be scheduled on an AWS Fargate virtual node (if a fargate profile is provisioned and configured) | `"fargate"` |
| `icap_components.md_icapsrv.resources.requests.memory` | Minimum reserved memory | `"2Gi"` |
| `icap_components.md_icapsrv.resources.requests.cpu` | Minimum reserved cpu | `"2.0"` |
| `icap_components.md_icapsrv.resources.limits.memory` | Maximum memory limit | `"4Gi"` |
| `icap_components.md_icapsrv.resources.limits.cpu` | Maximum cpu limit | `"4.0"` |
| `icap_components.md_icapsrv.imagePullPolicy` | The imagePullPolicy for a container and the tag of the image affect when the kubelet attempts to pull (download) the specified image | `"IfNotPresent"` |
| `icap_components.md_icapsrv.livenessProbe.httpGet.path` | Health check endpoint | `"/readyz"` |
| `icap_components.md_icapsrv.livenessProbe.httpGet.port` | Health check port. It should be the same with icap_components.md_icapsrv.ports.rest_port | `8048` |
| `icap_components.md_icapsrv.livenessProbe.initialDelaySeconds` | The initialDelaySeconds field tells the kubelet that it should wait 30 seconds before performing the first probe | `30` |
| `icap_components.md_icapsrv.livenessProbe.periodSeconds` | The periodSeconds field specifies that the kubelet should perform a liveness probe every 10 seconds | `10` |
| `icap_components.md_icapsrv.livenessProbe.timeoutSeconds` | Number of seconds after which the probe times out. Defaults to 10 second. Minimum value is 1. | `10` |
| `icap_components.md_icapsrv.livenessProbe.failureThreshold` | The trick is to set up a startup probe with the same command, HTTP or TCP check, with a failureThreshold * periodSeconds long enough to cover the worse case startup time | `3` |
| `icap_components.md_icapsrv.strategy.type` | Deployment update strategy. `RollingUpdate` replaces the pods one by one | `"RollingUpdate"` |
| `icap_components.md_icapsrv.strategy.rollingUpdate.maxSurge` | Maximum number of pods that can be created over the desired number of pods during a rollout. Each extra pod needs one more license activation, see [Upgrades](#upgrades) | `0` |
| `icap_components.md_icapsrv.strategy.rollingUpdate.maxUnavailable` | Maximum number of pods that can be unavailable during a rollout | `1` |
| `nodeSelector` | `nodeSelector` is the simplest recommended form of node selection constraint | `{}` |
| `autoscaling.enabled` | Enable feature HPA (Horizontal Pod Autoscaler) for MD ICAP Server | `false` |
| `autoscaling.minReplicas` | This field indicates the number minimum of the pods | `1` |
| `autoscaling.maxReplicas` | This field indicates the number maximum of the pods | `10` |
| `autoscaling.metrics` |  | `[{"type":"Resource","resource":{"name":"cpu","target":{"type":"Utilization","averageUtilization":60}}},{"type":"Resource","resource":{"name":"memory","target":{"type":"Utilization","averageUtilization":60}}}]` |
| `autoscaling.behavior` |  | `{"scaleDown":{"stabilizationWindowSeconds":300,"policies":[{"type":"Percent","value":100,"periodSeconds":15}],"selectPolicy":"Max"},"scaleUp":{"stabilizationWindowSeconds":60,"policies":[{"type":"Percent","value":100,"periodSeconds":15},{"type":"Pods","value":4,"periodSeconds":15}],"selectPolicy":"Max"}}` |

## Upgrades
Upgrade MD ICAP Server by changing `icap_components.md_icapsrv.image` (or by installing a newer chart) and running `helm upgrade`. The Deployment replaces the pods with a rolling update.

### Rolling update strategy and license activations
Each MD ICAP Server pod uses one license activation. A pod releases its activation when it shuts down, and its replacement activates when it starts.

The default strategy runs no extra pod, so a rollout holds no more activations than `replicas` once each stopped pod has deactivated:
```yaml
icap_components:
  md_icapsrv:
    strategy:
      type: RollingUpdate
      rollingUpdate:
        maxSurge: 0        # no extra pod
        maxUnavailable: 1  # replace one pod at a time
```

| Replicas | Activations in the license | During `helm upgrade` |
| --- | --- | --- |
| 1 | 1 | Short outage: the only pod stops before its replacement is ready |
| 2 or more | Same as replicas | One pod is replaced at a time while the others keep serving. See [Database upgrade](#database-upgrade) for upgrades that change the database schema |

Kubernetes starts the replacement as soon as the old pod is told to stop, without waiting for it to exit. The old pod deactivates early in its shutdown and the new pod retries a failed activation for about 30 seconds, so the activation normally passes from one to the other. If the new pod logs `License activation failed` and stays unlicensed (for example the old pod could not reach `activation_server`), restart it with `kubectl delete pod <pod>` after the old pod is gone.

To keep serving during a rollout run at least 2 replicas, which needs a license with at least 2 activations. With `autoscaling.enabled`, the license needs `autoscaling.maxReplicas` activations and `autoscaling.minReplicas` should be 2 or more.

If the license has at least one activation more than the number of replicas, you can start the new pod before the old one stops:
```yaml
      rollingUpdate:
        maxSurge: 1
        maxUnavailable: 0
```
Do not use this with a license that has only as many activations as replicas: the extra pod cannot activate, never becomes ready, and the rollout stops until it is rolled back.

### Database upgrade
A new MD ICAP Server version can change the database schema. The upgrade is automatic and happens in place, in the same database:

1. The first pod of the new version compares the schema version in the database with its own. If the database is older, it upgrades all schemas (settings, processing history, audit) before it starts serving.
2. While the upgrade runs the pod answers `503` on `/readyz`, so it is not ready and receives no traffic. The time depends mostly on the amount of processing history.
3. The next new pods find the database already upgraded and start normally. The default strategy starts one new pod at a time. The upgrade is not protected against two pods running it together, and with `autoscaling.enabled` a scale-up during the rollout can start more new pods at once: for an upgrade that changes the schema, keep the replica count fixed (`autoscaling.enabled: false`, or `minReplicas` equal to `maxReplicas`) until the first new pod is ready.

Before upgrading to a new MD ICAP Server version:
- **Back up the database** (`pg_dump`, or a snapshot of the managed PostgreSQL). The schema upgrade only goes forward: an older MD ICAP Server version cannot use a database upgraded by a newer one.
- The liveness probe also uses `/readyz`. With the default values a pod that is not ready about 90 seconds after it starts is restarted, which would interrupt a long upgrade. For a database with a large processing history, raise `icap_components.md_icapsrv.livenessProbe.failureThreshold` for the upgrade, or lower `icap_components.md_icapsrv.data_retention.processing_history` beforehand so less history has to be upgraded.
- Pods of the old version that are still running share the database with the new version during the rollout and are not guaranteed to keep working after the schema was upgraded. For a version upgrade that must not fail requests, plan a maintenance window, or run it first on a copy of the database to measure it.

### Rollback
- A rollout that does not change the MD ICAP Server version (values change, same image) can be rolled back with `helm rollback`.
- After a version upgrade has upgraded the database, `helm rollback` alone is not enough, because the previous version cannot use the upgraded schema. Scale MD ICAP Server to 0, restore the database backup taken before the upgrade, then run `helm rollback` to the previous revision.
- If a new pod never becomes ready, the old pods that have not been replaced yet keep running. Check the pod log, then fix the cause or roll back as above.

## Licensing automation
Each MD ICAP Server pod activates the license when it starts and deactivates it when it stops, so each running pod uses one activation of the license key.

| Scenario | What happens |
| --- | --- |
| First deployment, pod restart, scale up | The new pod activates with `mdicapsrv_license_key` (or with the OPSWAT License Manager Server when `olms.enabled` is `true`) |
| Scale down, upgrade, `helm uninstall` | The stopping pod receives `SIGTERM` and deactivates its license before it exits |
| Pod killed without a graceful stop (OOM kill, node loss, forced delete) | The pod cannot deactivate, so its activation stays in use until licensing cleanup returns it |

### Licensing cleanup
`licensing_cleanup.enabled` (default `true`) returns the activations of pods that died without deactivating. It applies to activation-key licensing only; with `olms.enabled` the OPSWAT License Manager Server tracks the activations itself.

- Each pod records its license deployment ID in the Secret named by `icap_components.md_icapsrv.custom_secret` (default `mdicap-licensing`) after it activates, and removes the entry after it deactivates.
- When a pod starts, it deactivates every deployment ID in that Secret whose pod no longer exists, then removes the entry.

With the flag enabled the chart:
- sets `LICENSING_CLEANUP: "true"` in the `mdicapsrv-env` ConfigMap
- creates the `custom_secret` Secret (kept on `helm uninstall`)
- creates the `mdicapsrv-worker-role` Role and the `mdicapsrv-worker-global` RoleBinding for the MD ICAP Server service account: `get`/`list` on pods, and `get`/`patch` on the `custom_secret` Secret only

To run MD ICAP Server without access to the Kubernetes API, disable it:
```yaml
licensing_cleanup:
  enabled: false
```
The Role, the RoleBinding and the Secret are then not created (the Role and RoleBinding are still created with pod `get`/`list` only when `cleanup_db.enabled` is `true`, because the cleanup job lists the pods). Activations left by pods that died without a graceful stop must then be released from [My OPSWAT](https://my.opswat.com).

Notes:
- Changing `licensing_cleanup.enabled` on an installed release replaces the MD ICAP Server pods (rolling update), because the pods read the setting only when they start.
- If you override `icap_components.md_icapsrv.env` with a list that still contains `LICENSING_CLEANUP`, that entry takes precedence over the ConfigMap. Remove it and use `licensing_cleanup.enabled`.
- The pods need outbound access to `activation_server` (directly or through `proxy.*`) to activate and deactivate.

Troubleshooting:

| Symptom | Check |
| --- | --- |
| License runs out of activations after pods crashed | `licensing_cleanup.enabled` is `true`, the Role and RoleBinding exist, and a new pod has started since (cleanup runs at pod start) |
| `K8s API error (deactivate_zombie_pods)` or `(deactivate_term)` with `403` in the pod log | The Role or RoleBinding is missing, or `custom_secret` does not match the Secret name |
| `The license failed to deactivate` in the pod log | The pod cannot reach `activation_server`; check egress and `proxy.*` |
| Which activations the release holds | `kubectl get secret mdicap-licensing -o jsonpath='{.data}'` lists one entry per running pod |

## Notice
- Set "import_configuration" to false if you do not have file "mdicapsrv-config.json" in "/opt/opswat/mdicapsrv-config.json". By this option, after finish installation you must config MD ICAP Server manually or import an existing configuration by import/export feature.
- To have a file "mdicapsrv-config.json" correctly, please install a MD ICAP Server, do configuration setting then use export feature to get the json config file.
- Please specific value of the secret template file for enable HTTPS, ICAPS or NGINXs. Need to mapping the key of the secret HTTPS, ICAPS and NGINXS with `*.certSecretSubPath` and `*.certKeySecretSubPath`
## Release note
- [Reference document](https://www.opswat.com/docs/mdicap/release-notes/release-notes)