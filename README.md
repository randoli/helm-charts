# Randoli Data Plane

## How to install the Randoli Data Plane & Observability Agent

### Prerequisits.
You need to setup an Account using the [Signup page](https://signup.randoli.io/?product=observability%2Bcost) 
For more information please check the [Getting Start Guide](https://docs.insights.randoli.io/getting-started/step-0)

[!Tip]
If it's your first time, we recommend you read the `Getting Started Guide` and follow **guided onboarding flow** when you sign up for the account

### Helm Chart Installation
Create the namespace & apply the secrets downloaded from the Console
```
kubectl create ns randoli-agents
kubectl create -f xxxx-credentials.yaml
```

Add the repository
```
helm repo add randoli https://helm.randoli.io
```

Install the Helm Chart
```
helm install randoli randoli/randoli-agent -n randoli-agents --set tags.costManagement=true --set tags.observability=true
```

For more details see [Randoli Product Documentation](https://docs.randoli.io/getting-started/step-0).

## Chart Structure

```
charts/
├── randoli-agent/           # Umbrella chart (main entry point)
│   ├── Chart.yaml           # Subchart deps with tags/conditions (no repository: URLs needed)
│   ├── values.yaml          # Agent-specific config only (global, observability, agent image/db)
│   ├── charts/              # Pre-packaged wrapper .tgz files — regenerate via workflow above
│   └── templates/
│       ├── _helpers.tpl     # Shared helpers (namespace, labels, URL builders, enable flags)
│       ├── statefulset-agent.yaml
│       ├── randoli-logs/    # Vector pipeline CRs
│       ├── randoli-network/ # Network flow collector CRs
│       ├── randoli-otel/    # OpenTelemetry Collector + Instrumentation CRs
│       └── randoli-tproxy/  # Telemetry proxy deployment
│
├── prometheus/              # Wraps prometheus-community/prometheus@26.0.1 (default metrics backend)
│   ├── templates/_helpers.tpl  # Only: prometheus.opencost.url + prometheus.networkCostMetrics.url
│   └── values.yaml          # under prometheus: key — scrape configs, retention, server naming
├── victoria-metrics/        # Wraps victoria-metrics/victoria-metrics-single@0.40.1 (alt metrics backend)
│   ├── templates/_helpers.tpl              # opencost + networkCostMetrics scrape URLs
│   ├── templates/configmap-scrape-config.yaml  # randoli-vm-scrape-config (vmsingle self-scrape)
│   └── templates/rbac-nodes-proxy.yaml     # nodes/proxy grant for the kubelet/cadvisor jobs
├── victoria-metrics-alert/  # Wraps victoria-metrics/victoria-metrics-alert@0.42.1 (vmalert + Alertmanager)
├── node-exporter/           # Wraps prometheus-community/prometheus-node-exporter@4.42.0 (VictoriaMetrics mode only)
├── kube-state-metrics/      # Wraps prometheus-community/kube-state-metrics@5.27.0 (VictoriaMetrics mode only)
├── loki/                    # Wraps grafana/loki@6.49.0
├── tempo/                   # Wraps grafana/tempo@1.24.1
├── opentelemetry-operator/  # Wraps open-telemetry/opentelemetry-operator@0.86.4
├── vertical-pod-autoscaler/ # Wraps kubernetes/vertical-pod-autoscaler@0.8.1
├── cost-management/         # Wraps opencost/opencost@1.42.0
│   ├── templates/configmap-disabled-metrics.yaml  # Creates randoli-cost-metrics-config ConfigMap
│   └── templates/configmap-network-metrics.yaml   # randoli-network-cost-metrics-config (sidecar metrics URL)
├── security-scans/          # Wraps kubescape/kubescape-operator@1.40.5
├── logs/                    # Wraps kaasops/vector-operator@0.9.0
└── network/                 # Wraps netobserv/netobserv-operator@1.8.2
```

## Metrics backend (Prometheus vs VictoriaMetrics)

The agent stores and queries metrics in one of two interchangeable backends.
Both are PromQL-compatible, so every consumer (agent, telemetry-proxy, netobserv
flow-collector, OpenCost and its network-cost sidecar) reads the same endpoint
from the shared `prometheus-server-endpoint` helper — only the bundled store and
the OTLP ingest path differ.

| Backend           | Backing charts                                                   | Use it when                                                                                       |
|-------------------|------------------------------------------------------------------|---------------------------------------------------------------------------------------------------|
| Prometheus        | `prometheus-community/prometheus` (default)                      | Default. Well-understood, fine for most clusters.                                                 |
| VictoriaMetrics   | `victoria-metrics-single` + `victoria-metrics-alert` (vmalert/Alertmanager) | You need more scalability — far higher cardinality and lower disk/RAM per sample than Prometheus. |

The backend is chosen by two `install` flags. They are **mutually exclusive**:
enable exactly one, or neither to use an external/managed store. Enabling both is
rejected with a clear error.

| Goal                         | Flags                                                                                         |
|------------------------------|-----------------------------------------------------------------------------------------------|
| Prometheus (default)         | *(none)*                                                                                      |
| VictoriaMetrics              | `--set global.prometheus.install=false --set global.victoriaMetrics.install=true`             |
| External Prometheus          | `--set global.prometheus.install=false` and set `global.prometheus.url`                       |
| External VictoriaMetrics     | as external Prometheus, plus `--set global.victoriaMetrics.external=true` (OTLP path, below)  |

Endpoint precedence: bundled Prometheus → bundled VictoriaMetrics → `global.prometheus.url`.

What VictoriaMetrics mode deploys:

| Component          | Service                             | Role                                                                 |
|--------------------|-------------------------------------|----------------------------------------------------------------------|
| `vmsingle`         | `randoli-obs-victoria-metrics:8428` | PromQL query (`/api/v1/query`), OTLP ingest (`/opentelemetry/v1/metrics`), self-scrape via `-promscrape.config` |
| `vmalert`          | `randoli-obs-vmalert:8880`          | Evaluates alert rules against vmsingle                               |
| Alertmanager       | `randoli-obs-alerts:9093`           | Same Service name as the Prometheus backend, so alerting wiring is unchanged |
| node-exporter, kube-state-metrics | same names as in Prometheus mode | The Prometheus chart bundles these; VictoriaMetrics mode installs the standalone wrappers instead |

### VictoriaMetrics-specific settings

- **OTLP path.** The OTel Collector exports to `<endpoint>/api/v1/otlp` for Prometheus
  and `<endpoint>/opentelemetry` for VictoriaMetrics. VictoriaMetrics answers HTTP 400
  on the Prometheus path and every OTLP metric (LLM tokens, span metrics) is dropped,
  so set `global.victoriaMetrics.external=true` when pointing `global.prometheus.url`
  at your own VictoriaMetrics.
- **Label limit.** vmsingle rejects any series with more than `-maxLabelsPerTimeseries`
  labels (upstream default 40). The cadvisor job copies every node label onto each
  series; on AKS per-container series exceed 40 and are silently dropped
  (`vm_rows_ignored_total{reason="too_many_labels"}`), leaving OpenCost with no
  CPU/memory usage. The wrapper sets it to `80`.
- **nodes/proxy RBAC.** The upstream ClusterRole omits `nodes/proxy`, which the
  kubelet/cadvisor scrape jobs need; the wrapper adds a separate ClusterRole for it.
- **OpenCost scrape interval.** OpenCost cannot read the scrape interval from
  VictoriaMetrics and falls back to `1m`, which matches its own scrape job.

### Retention

VictoriaMetrics defaults to **30-day retention**:

```
--set victoria-metrics.victoria-metrics-single.server.retentionPeriod=90d \
--set victoria-metrics.victoria-metrics-single.server.persistentVolume.size=100Gi
```

`retentionPeriod` units: `h` / `d` / `w` / `y` (a bare number = months), minimum
`24h`. Add alert rules under
`victoria-metrics-alert.victoria-metrics-alert.server.config.alerts.groups`.

### OTLP metric naming compatibility

Prometheus's OTLP receiver rewrites incoming OpenTelemetry metric and label names
to Prometheus conventions (dots → underscores, unit/`_total` suffixes). The
VictoriaMetrics wrapper enables `-opentelemetry.usePrometheusNaming=true` so
OTLP-ingested metrics get the same names and existing queries work unchanged.
Requires VictoriaMetrics ≥ `v1.142.0` (this chart ships `v1.145.0`).

> **Note:** the backend is chosen at install time. Historical data is not migrated
> between Prometheus and VictoriaMetrics — switching starts a fresh store.


## Tempo deployment mode

The chart ships two Tempo deployments and lets you pick exactly one at
install time:

| Mode           | Backing chart                  | Use it when                                                                                                                                  |
|----------------|--------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------|
| `singleBinary` | `grafana/tempo` (default)      | Small or single-tenant clusters. All Tempo components run in one pod; storage is a single PVC; quick to install with no external dependencies. This mode should not be used in production |
| `distributed`  | `grafana/tempo-distributed`    | Production / higher trace volume. Distributor, ingester, querier, query-frontend, and compactor each run as separate workloads so they can be scaled and (with object storage) made HA. |

Selection is controlled by two booleans under `observability.tempo`. They are mutually exclusive — set exactly one to `true`

```yaml
observability:
  tempo:
    singleBinary:
      enabled: true   # default
    distributed:
      enabled: false
```

Switching to distributed mode:

```
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set tags.observability=true \
  --set observability.tempo.singleBinary.enabled=false \
  --set observability.tempo.distributed.enabled=true
```

The agent's trace read/write endpoints follow the mode automatically:

| Mode           | OTLP ingest (gRPC)                                                  | HTTP query API                                                          |
|----------------|---------------------------------------------------------------------|-------------------------------------------------------------------------|
| `singleBinary` | `randoli-obs-tempo.<namespace>.svc:4317`                            | `http://randoli-obs-tempo.<namespace>.svc:3200`                         |
| `distributed`  | `randoli-obs-tempo-dist-distributor.<namespace>.svc:4317`           | `http://randoli-obs-tempo-dist-query-frontend.<namespace>.svc:3200`     |

To point the agent at a managed/external Tempo instead of either bundled deployment, set both URLs under `observability.traceConfig.storage.tempo`. These overrides take precedence over the mode-derived defaults.

Tempo's push and query use different protocols and ports (OTLP gRPC on `:4317` vs HTTP on `:3200`), so external Tempo always requires **both** URLs:

```
--set observability.traceConfig.storage.tempo.writeUrl=my-tempo-distributor.example.svc:4317 \
--set observability.traceConfig.storage.tempo.readUrl=http://my-tempo-query-frontend.example.svc:3200
```

When both fields are left empty (the default), the chart uses the in-cluster Tempo it ships and routes the push/query endpoints from the table above automatically.

Distributed mode defaults to local-filesystem storage on the ingester so the chart installs out of the box, but production deployments should point it at object storage (S3 / GCS / Azure):

```
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set observability.tempo.singleBinary.enabled=false \
  --set observability.tempo.distributed.enabled=true \
  --set tempoDistributed.tempo-distributed.storage.trace.backend=s3 \
  --set tempoDistributed.tempo-distributed.storage.trace.s3.bucket=<bucket> \
  --set tempoDistributed.tempo-distributed.storage.trace.s3.endpoint=s3.<region>.amazonaws.com
```

See the [upstream tempo-distributed values reference](https://github.com/grafana/helm-charts/blob/main/charts/tempo-distributed/values.yaml) for the full set of object-storage and per-component scaling knobs.

## Loki deployment mode

The chart ships two Loki deployments and lets you pick exactly one at
install time:

| Mode           | Backing chart                       | Use it when                                                                                                                                  |
|----------------|-------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------|
| `singleBinary` | `grafana/loki` (default)            | Small or single-tenant clusters. All Loki components run in one pod backed by a single PVC; quick to install with no external dependencies. This mode should not be used in production. |
| `distributed`  | `grafana/loki` (microservices mode) | Production / higher log volume. Distributor, ingester, querier, query-frontend, query-scheduler, compactor, and index-gateway each run as separate workloads so they can be scaled independently and (with object storage) made HA. |

Selection is controlled by two booleans under `observability.loki`. They are mutually exclusive — set exactly one to `true`

```yaml
observability:
  loki:
    singleBinary:
      enabled: true   # default
    distributed:
      enabled: false
```

Switching to distributed mode:

```
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set tags.observability=true \
  --set observability.loki.singleBinary.enabled=false \
  --set observability.loki.distributed.enabled=true
```

The agent's log push (Vector → Loki) and query (telemetry-proxy → Loki) endpoints follow the mode automatically:

| Mode           | Push endpoint                                                  | Query endpoint                                                          |
|----------------|----------------------------------------------------------------|-------------------------------------------------------------------------|
| `singleBinary` | `randoli-obs-loki.<namespace>.svc:3100`                        | `randoli-obs-loki.<namespace>.svc:3100`                                 |
| `distributed`  | `randoli-obs-loki-dist-distributor.<namespace>.svc:3100`       | `randoli-obs-loki-dist-query-frontend.<namespace>.svc:3100`             |

To point the agent at an external Loki instead of either bundled deployment, set the URLs under `observability.logs.loki`. These overrides take precedence over the mode-derived defaults.

- **External distributed Loki** — set both endpoints (Vector pushes to the distributor, telemetry-proxy reads from the query-frontend):
  ```
  --set observability.logs.loki.writeUrl=http://my-loki-distributor.example.svc:3100 \
  --set observability.logs.loki.readUrl=http://my-loki-query-frontend.example.svc:3100
  ```
- **External single-binary Loki** — set only `writeUrl`; `readUrl` falls back to it:
  ```
  --set observability.logs.loki.writeUrl=http://my-loki.example.svc:3100
  ```

When both fields are left empty (the default), the chart uses the in-cluster Loki it ships and routes the push/query endpoints from the table above automatically.

Distributed mode requires real object storage — distributed Loki cannot use the local filesystem, and the bundled MinIO subchart is **off by default** so production installs aren't silently backed by an in-cluster PVC. You must point Loki at a cloud object store (S3 / GCS / Azure) at install time:

```
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set observability.loki.singleBinary.enabled=false \
  --set observability.loki.distributed.enabled=true \
  --set lokiDistributed.loki.loki.storage.type=s3 \
  --set lokiDistributed.loki.loki.storage.s3.region=us-east-1 \
  --set lokiDistributed.loki.loki.storage.bucketNames.chunks=my-loki-chunks \
  --set lokiDistributed.loki.loki.storage.bucketNames.ruler=my-loki-ruler \
  --set lokiDistributed.loki.loki.storage.bucketNames.admin=my-loki-admin
```

GCS and Azure examples (with their auth knobs) live in the [wrapper values file](charts/loki-distributed/values.yaml). See the [upstream loki values reference](https://github.com/grafana/loki/blob/main/production/helm/loki/values.yaml) for the full set of object-storage and per-component scaling knobs.

## Telemetry proxy

The Telemetry Proxy (`randoli-tproxy`) acts as the bridge in between Cluster and the Randoli Platform and faciliates querying logs, traces and metrics on demand.
The config lives under `observability.telemetry.proxy.*`:

| Value | Purpose | Default |
|-------|---------|---------|
| `observability.telemetry.proxy.image` | Container image for the proxy Deployment | `docker.io/randoli/telemetry-proxy:0.1.2` |
| `observability.telemetry.proxy.cors` | `CORS_ALLOW_ORIGIN` — `*` or comma-separated origin list. Empty uses `CONSOLE_URL` from the agent secret; a non-empty value overrides it. | `"*"` |
| `observability.telemetry.proxy.keycloakIssuer` | `KEYCLOAK_ISSUER_URL` — Keycloak realm issuer URL. Empty falls back to `https://sso.randoli.io/auth/realms/sso`. | unset |
| `observability.telemetry.proxy.tunnelServerUrl` | `TUNNEL_SERVER_URL` — only injected into the proxy ConfigMap when non-empty. | `""` |
| `observability.telemetry.proxy.mode` | `MODE` — only injected into the proxy ConfigMap when non-empty. | `""` |

`tunnelServerUrl` and `mode` are additive: leaving them empty omits the corresponding env vars from the proxy's ConfigMap entirely, 
so the proxy image's built-in defaults apply. Example:
```
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set tags.observability=true \
  --set observability.telemetry.proxy.keycloakIssuer=https://sso.example.com/auth/realms/randoli \
  --set observability.telemetry.proxy.tunnelServerUrl=https://tunnel.example.com \
  --set observability.telemetry.proxy.mode=tunnel
```

## Log collection namespace filtering

Vector's `kubernetes_logs` source tails container logs from every namespace by
default. Two list knobs let you scope what it watches; filtering is applied at
the Kubernetes API server via field selectors, so Vector never opens log
files for namespaces outside the allowed set.

```yaml
observability:
  logs:
    includeNamespaces: []   # allow-list — if non-empty, ONLY these are tailed
    excludeNamespaces: []   # deny-list  — tail everything except these
```

- `includeNamespaces` renders one `kubernetes_logs` source per namespace, each
  pinned with `extra_field_selector: metadata.namespace=<ns>` (field selectors
  can't OR, so we run one watch per included namespace — cheap up to a few
  dozen).
- `excludeNamespaces` renders a single source with AND-ed `metadata.namespace!=...`
  clauses on `extra_field_selector`.
- If both lists are set, `includeNamespaces` wins and `excludeNamespaces` is
  ignored — the allow-list is already a strict scope.
- Leave both empty (the default) to tail every namespace in the cluster.

Examples:

```
# Only collect logs from the application namespaces
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set tags.observability=true \
  --set 'observability.logs.includeNamespaces={app-prod,app-stage}'

# Collect everything except system namespaces
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set tags.observability=true \
  --set 'observability.logs.excludeNamespaces={kube-system,kube-public,kube-node-lease}'
```

## Storage and retention

Each observability backend (Prometheus, Loki, Tempo) exposes three config options at the umbrella chart level: data retention period, PVC size, and storage
class. The defaults set 30 days of retention across all three.

| Backend                | Retention                                                                          | PVC size                                                                            | StorageClass                                                                          |
|------------------------|------------------------------------------------------------------------------------|-------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------|
| Prometheus             | `prometheus.prometheus.server.retention` (default `7d`)                            | `prometheus.prometheus.server.persistentVolume.size` (`50Gi`)                       | `prometheus.prometheus.server.persistentVolume.storageClass`                          |
| VictoriaMetrics        | `victoria-metrics.victoria-metrics-single.server.retentionPeriod` (default `30d`)  | `victoria-metrics.victoria-metrics-single.server.persistentVolume.size` (`50Gi`)    | `victoria-metrics.victoria-metrics-single.server.persistentVolume.storageClassName`   |
| Loki (single-binary)   | `loki.loki.loki.limits_config.retention_period` (default `168h`)                   | `loki.loki.singleBinary.persistence.size` (`100Gi`)                                 | `loki.loki.singleBinary.persistence.storageClass`                                     |
| Loki (distributed)     | `lokiDistributed.loki.loki.limits_config.retention_period` (default `720h`)        | `lokiDistributed.loki.ingester.persistence.claims[0].size` (`50Gi`, per ingester replica) | `lokiDistributed.loki.ingester.persistence.claims[0].storageClass`              |
| Tempo (single-binary)  | `tempo.tempo.tempo.retention` (default `168h`)                                     | `tempo.tempo.persistence.size` (`50Gi`)                                             | `tempo.tempo.persistence.storageClassName`                                            |
| Tempo (distributed)    | `tempoDistributed.tempo-distributed.compactor.config.compaction.block_retention` (default `168h`) | `tempoDistributed.tempo-distributed.ingester.persistence.size` (`50Gi`, per ingester replica) | `tempoDistributed.tempo-distributed.ingester.persistence.storageClass`                |

Example: change Prometheus to 14 days, Loki to 30 days, Tempo to 3 days,
and target a specific storage class for each:

```
helm install randoli randoli/randoli-agent -n randoli-agents \
  --set tags.observability=true --set tags.costManagement=true \
  --set prometheus.prometheus.server.retention=14d \
  --set prometheus.prometheus.server.persistentVolume.storageClass=gp3-retain \
  --set loki.loki.loki.limits_config.retention_period=720h \
  --set loki.loki.singleBinary.persistence.storageClass=gp3-retain \
  --set tempo.tempo.tempo.retention=720h \
  --set tempo.tempo.persistence.storageClassName=gp3-retain
```

The Tempo row above is for `singleBinary` mode (the default). In
`distributed` mode the equivalent flags are
`tempoDistributed.tempo-distributed.compactor.config.compaction.block_retention`
and `tempoDistributed.tempo-distributed.ingester.persistence.storageClass`.

Notes:
- Prometheus also accepts a `retentionSize` cap (default `45GB`) which works as a disk-usage safety net independent of the time window.
- Loki retention is enforced by the compactor on the TSDB store; the chart enables `retention_enabled: true` automatically when retention is set.
- An empty StorageClass value means "use the cluster's default StorageClass". Use a StorageClass with `reclaimPolicy: Retain` if you want PVs to survive PVC deletion.
## Persistent storage retention

The charts deliberately **do not delete PersistentVolumeClaims** for the agent database (`data-randoli-db-0`), Loki, Tempo (single-binary and distributed-mode ingester), or Prometheus on `helm uninstall`. Their PVCs (and the underlying PVs) survive uninstall so data is not lost by accident.

If you no longer need the data, delete the PVCs manually after uninstall:

```
kubectl -n randoli-agents get pvc
kubectl -n randoli-agents delete pvc <name>
```

Whether the underlying PV is then deleted or retained depends on the `reclaimPolicy` of the StorageClass that provisioned it (`Delete` is the default for most cloud StorageClasses). Use a StorageClass with `reclaimPolicy: Retain` if you want PVs to survive PVC deletion as well.

Note: because the PVCs are kept (`helm.sh/resource-policy: keep` / `persistentVolumeClaimRetentionPolicy: Retain`), reinstalling into the same namespace will fail with "object already exists" unless you adopt the existing PVCs — use `helm install --take-ownership` (Helm 3.10+) or delete the orphaned PVCs first.

## Upgrading

### Agent database: GizmoSQL/DuckDB → PostgreSQL

Starting with this release the agent database is PostgreSQL (StatefulSet and
Service `randoli-db`, volume `data-randoli-db-0`), replacing the GizmoSQL/DuckDB
server `randoli-fsqld`. The agent, tproxy and the SRE agent connect to it with
their own roles (`agent`, `tproxy`, `sre_agent`); the passwords are generated
into the `randoli-agent-db` secret by the chart's pre-install/pre-upgrade hook.
The agent pod applies the schema migrations in its `migrate` init container.

To use a PostgreSQL server you manage (16+), set `global.db.external.enabled=true`
with `global.db.external.host`, `.sslmode` and `.existingSecret` (keys
`agent-password`, `sre-agent-password`, `tproxy-password`). Create the database
(`randoli`, owned by `agent`) and the three login roles beforehand.

**Upgrading an install that ran the GizmoSQL/DuckDB-based chart:** data in the
old database is not carried over. Uninstall the release and install this version
fresh (the agent re-discovers the cluster and rebuilds its state). The old
DuckDB volume is kept by Helm (`helm.sh/resource-policy: keep`); delete it once
it is no longer needed:

```
kubectl -n randoli-agents delete pvc randoli-agent
```


### Updating CRDs

This chart ships its Custom Resource Definitions in `charts/randoli-agent/crds/`:

| CRD | File |
|-----|------|
| `telemetrybackends.telemetry.randoli.io` | `crd-telemetrybackends.yaml` |
| `podmonitors.monitoring.coreos.com` | `crd-podmonitors.yaml` |
| `prometheusrules.monitoring.coreos.com` | `crd-prometheusrules.yaml` |
| `servicemonitors.monitoring.coreos.com` | `crd-servicemonitors.yaml` |

Helm applies CRDs from the `crds/` directory **only on `helm install`** — it **never installs or updates them on `helm upgrade`** (this is Helm's documented behavior). Once a CRD exists in the cluster it persists, so ordinary upgrades work. But when a release introduces a **new** CRD (or ships a **changed** CRD schema), you must apply the CRDs yourself before upgrading, otherwise the upgrade fails with e.g.:

```
Error: UPGRADE FAILED: resource mapping not found for name: "randoli-prometheus" ...
no matches for kind "TelemetryBackend" in version "telemetry.randoli.io/v1"
ensure CRDs are installed first
```

Apply/refresh the CRDs from the chart version you are about to install, then run the upgrade:

```
# Pull the target chart version and apply its CRDs (drop --devel for stable releases)
helm pull randoli/randoli-agent --version <version> --devel --untar
kubectl apply -f randoli-agent/crds/

# Wait for the API server to register them, then upgrade as normal
kubectl wait --for=condition=established --timeout=60s \
  crd/telemetrybackends.telemetry.randoli.io
helm upgrade randoli randoli/randoli-agent -n randoli-agents \
  --set tags.observability=true --set tags.costManagement=true --set tags.security=true
```

`kubectl apply` is non-destructive: it creates missing CRDs and patches changed ones without touching existing custom resources. **Never `kubectl delete` a CRD to "refresh" it** — deleting a CRD cascade-deletes every custom resource of that type.

> On a brand-new cluster you can skip this step — a fresh `helm install` applies the `crds/` directory automatically.

#### Vector Operator CRDs

The Vector Operator CRDs (`*.observability.kaasops.io`) are not in `charts/randoli-agent/crds/`. They come from the upstream `vector-operator` subchart, so `kubectl apply -f randoli-agent/crds/` does not update them. Apply them from the upstream chart whenever the bundled `vector-operator` version changes:

```
helm pull vector-operator --repo https://kaasops.github.io/vector-operator/helm \
  --version 0.9.0 --untar
kubectl apply --server-side --force-conflicts -f vector-operator/crds/
```

- `--server-side` is required: three of these CRDs are larger than the 256 KiB annotation limit of client-side `kubectl apply`.
- `--force-conflicts` takes field ownership from Helm, which created the CRDs on the first install.

**Upgrading from `vector-operator` 0.8.1 (randoli-agent 2.3.x and earlier) on Kubernetes 1.36+ requires this step.** The 0.8.1 CRDs declare the pipeline hash status fields as `int32`, but the operator stores a `uint32` CRC32 hash. Kubernetes 1.36 started enforcing numeric formats in CRD schemas ([kubernetes#136582](https://github.com/kubernetes/kubernetes/pull/136582)), so the API server rejects about half of all status updates. A pipeline whose status update is rejected never gets `configCheckResult: true`, and the operator never adds it to the Vector agent config. For example, the Loki log pipeline can silently stop shipping logs. The operator logs show:

```
status: Invalid value: "": Checked value must be of type integer with format int32 in LastAppliedPipelineHash
```

Clusters on Kubernetes 1.35 or older ignore the format and are not affected until they upgrade. Validation ratcheting keeps existing out-of-range values, but the next pipeline change with a hash above 2147483647 fails. The 0.9.0 CRDs store these fields as `int64`.

### FlowCollector field-ownership conflict

`helm upgrade` may fail with a server-side-apply field-ownership conflict on the netobserv `FlowCollector`:

```
Error: UPGRADE FAILED: conflict occurred while applying object /cluster flows.netobserv.io/v1beta2,
Kind=FlowCollector: Apply failed with 1 conflict:
conflict with "manager" using flows.netobserv.io/v1beta2: .spec.exporters
```

The `FlowCollector` named `cluster` is templated by this chart, but the netobserv-operator reconciles the same CR and writes back to `.spec.exporters` under its own field-manager (`"manager"`). Once that happens, Kubernetes records the operator as the field owner and rejects a subsequent Helm apply that tries to overwrite it.

Pass `--force-conflicts` on upgrade (Helm 3.14+) to take ownership back and overwrite the operator's value:

```
helm upgrade randoli randoli/randoli-agent -n randoli-agents \
  --force-conflicts \
  --set tags.observability=true --set tags.costManagement=true --set tags.security=true
```

This is safe: the chart template is the intended source of truth for `.spec.exporters`; the netobserv-operator only writes defaults / normalization back into the field.
