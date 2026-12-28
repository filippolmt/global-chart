# Global Helm Chart

[![Artifact Hub](https://img.shields.io/endpoint?url=https://artifacthub.io/badge/repository/global-chart)](https://artifacthub.io/packages/search?repo=global-chart)

Reusable Helm chart providing configurable building blocks—Deployments, StatefulSets, DaemonSets, Services, Ingress, Jobs, ExternalSecrets, and more—for broadly adaptable Kubernetes applications.
The chart supports **multiple workloads** in a single release, each with independent configuration. CronJobs and Hooks can be defined at root level or inside workloads to inherit their configuration.

## Chart scope at a glance

- **Multi-workload support**
  Define multiple independent workloads under `workloads.*`. Each gets its own Service, ConfigMap, Secret, ServiceAccount, NetworkPolicy and, except a DaemonSet, HPA and PDB.
- **StatefulSets**
  `kind: StatefulSet` on a `workloads` entry renders a StatefulSet instead of a Deployment, with one claim per pod from `volumeClaimTemplates` and a headless governing Service (see [Stateful workloads](#stateful-workloads-kind-statefulset)). Everything else about the entry stays the same.
- **DaemonSets**
  `kind: DaemonSet` renders one pod per eligible node, for a log collector, a metrics agent or a node cache (see [One pod per node](#one-pod-per-node-kind-daemonset)).
- **Workload primitives**
  Image can be a string (`nginx:1.25`) or a map (`repository/tag/digest`), held by the schema to the reference grammar the kubelet parses; `tag` is a string, so quote a numeric-looking one (`"1.20"`). Probes, resources, autoscaling (HPA), scheduling constraints, extra containers/init containers, pod recreation bumps, and ConfigMap/Secret `envFrom` are all configurable. `command`/`args` override the image entrypoint per workload, so one image can back several workloads (web, worker, …); they are never inherited by the workload's hooks/cronJobs.
- **Networking**
  First-class Service configuration (with per-service annotations) plus optional Ingress with TLS, class annotations, and routes to specific workloads. DNS options and host aliases can be defined per workload.
  HTTP reaches the workloads through an Ingress, Gateway API HTTPRoutes (`httpRoute` for one, `httpRoutes` for one per entry), or both (see [Moving from an Ingress to the Gateway API](#moving-from-an-ingress-to-the-gateway-api)). Ports that are not HTTP go through TCPRoutes and UDPRoutes (`tcpRoutes`, `udpRoutes`), alongside them (see [Exposing a TCP or UDP port](#exposing-a-tcp-or-udp-port-through-a-gateway)). A `workload:` backend picks a port of its Service by name with `portName`. One port that must be exposed apart from the others, such as STUN on a LoadBalancer, gets a Service of its own through `extraServices` (see [Exposing one port outside the Gateway](#exposing-one-port-outside-the-gateway)).
  Envoy Gateway users can opt into [per-HTTPRoute Basic Auth](#protecting-an-httproute-with-envoy-basic-auth); stable credentials require the Argo CD configuration below. Or into [per-HTTPRoute JWT authentication](#protecting-an-httproute-with-envoy-jwt-authentication), such as the token an identity-aware proxy injects.
  A workload's `networkPolicy` selects its own pods; `networkPolicies` renders one NetworkPolicy per entry on the pods its `podSelector` picks, such as a default deny of the namespace (see [NetworkPolicies beyond one workload](#networkpolicies-beyond-one-workload)).
- **Configuration distribution**
  Inline ConfigMap/Secret data, mounted config files (single file) or bundles (projected lists of files), and `volumes` in the native Kubernetes form (any volume source) are supported.
- **Lifecycle and batch**
  Helm hook jobs and CronJobs can be defined in two ways:
  - **Root level** (`hooks.*`, `cronJobs.*`): Standalone, use `fromWorkload` to copy image and its `pullPolicy` from a workload
  - **Inside workloads** (`workloads.*.hooks`, `workloads.*.cronJobs`): Inherit image, configMap, secret, serviceAccount, hostAliases, podSecurityContext, securityContext, dnsConfig (cronJobs), nodeSelector, tolerations, affinity, priorityClassName, and more from the parent workload
  - `priorityClassName` is inherited too: a cronjob of a workload with a preempting PriorityClass can evict other pods on every run. Set `priorityClassName: ""` on the job (or a lower class) to stop it
  - A workload-scope job's `envFrom` adds its own `envFromConfigMaps` / `envFromSecrets` after the workload's, never replacing them. To drop what it inherits, set `false` on `inheritWorkloadConfigMap` / `inheritWorkloadSecret` (the generated ConfigMap/Secret) or `inheritWorkloadEnvFromConfigMaps` / `inheritWorkloadEnvFromSecrets` (the workload's lists)
  - Hook prerequisite ConfigMap/Secret are created automatically with correct weight ordering
  - A `pre-*` or `post-delete` hook can read a Secret produced by the release's own `externalSecrets`: reference it by key (see [Reading an ExternalSecret from a hook](#reading-an-externalsecret-from-a-hook))
- **Secret management**
  ExternalSecret resources with required field validation to avoid silent misconfigurations. Each entry maps a single remote key (`remote`/`secretkey`), many keys into one Secret via a `data` list, or pulls in bulk via `dataFrom` (`extract`/`find`). `secretStores` renders a *release secret store*: a namespaced `SecretStore` on GCP Secret Manager with Workload Identity, named after its key, and the ServiceAccount it authenticates as (ADR 0025). A `pre-*` or `post-delete` hook that reads it gets a copy, `<store>-hook`, which with a release-created ServiceAccount authenticates as `<sa>-hook`: that name needs its own IAM binding, which `serviceAccount.create: false` avoids when no other entry of the release creates that ServiceAccount; offline, `helm template` needs `--api-versions external-secrets.io/v1/SecretStore`.
- **RBAC**
  Create Roles, ServiceAccounts, and RoleBindings for fine-grained access control.
- **Global values**
  `global.imageRegistry`, `global.imagePullSecrets`, `global.commonLabels`, `global.commonAnnotations` apply across all resources.
  - The Jobs and pods of a cronjob carry the chart's labels and `global.commonLabels`, with `app.kubernetes.io/component` set to `<workload>-cron`, or `cron` at root scope. They never carry `app.kubernetes.io/name` or `app.kubernetes.io/instance`, so no workload selector matches them. The labels do not say which release a pod belongs to: with two releases in one namespace, add a label of your own to `global.commonLabels`
- **Validation**
  JSON Schema Draft 2019-09 (`values.schema.json`) for input validation and IDE autocomplete. Name collision detection at render time, and a null `configMap` / `secret` value fails there, naming its values path.
- **Out of scope**
  The chart renders Deployments, StatefulSets, DaemonSets, CronJobs and hook Jobs, and only what its schema and templates can validate. There is no free-form manifest field (`extraObjects`, `rawResources`): an object the chart cannot validate belongs in another chart or in the application's own manifests. Keep `--skip-schema-validation` out of CI; it is a one-off way out for a Kubernetes field the chart does not list yet. See [ADR 0019](docs/adr/0019-the-chart-renders-only-what-it-can-validate.md).

## Prerequisites

- Helm >= 3.18.6 (Helm 4 supported). Below it, the schema closures of the four job
  composites (`cronJobs` and `hooks`, both scopes) and of `httpRoute` / `httpRoutes`
  are ignored without a word, so a typo there renders instead of being rejected. `helm install`/`upgrade` warn about it
- Kubernetes 1.27 or newer — the floor is a StatefulSet's `persistentVolumeClaimRetentionPolicy`, on by default from 1.27: below it the API server drops the field without a word, and with it the claims' `Retain`
- Docker (for unit tests, kubeconform, kube-linter, helm-docs)

## Quick start

Writing values for an application, alone or with an LLM: start from
[`docs/values-authors/`](docs/values-authors/README.md), the short guide and its examples.

```bash
# Add the chart repository
helm repo add global-chart https://filippolmt.github.io/global-chart
helm repo update

# Install with your values
helm upgrade --install my-release global-chart/global-chart \
  --namespace my-namespace \
  --create-namespace \
  --values path/to/values.yaml
```

## Decide before the first install: the immutable selector

A workload's `spec.selector` is immutable in Kubernetes, whatever the workload's kind. This chart builds it
from three labels, and two of them are worth a decision *before* the release
exists, because changing them later fails the upgrade:

| Selector label | Value | Changed by |
|----------------|-------|------------|
| `app.kubernetes.io/name` | the **chart** name, `global-chart` | `nameOverride` |
| `app.kubernetes.io/instance` | the release name | `helm upgrade --install <name>` |
| `app.kubernetes.io/component` | the key under `workloads` | renaming that key |

`app.kubernetes.io/name` defaults to the chart name rather than to your
application's name — that is what a generic chart knows about itself. The
application's identity lives in `helm.sh/chart`, the release name, and the
workload key. If you want the conventional per-application value, set
`nameOverride` at the first install:

```yaml
nameOverride: dify   # app.kubernetes.io/name: dify, instead of global-chart
```

Setting or changing it on a release that already exists produces:

```
Deployment.apps "dify-api" is invalid: spec.selector: ... field is immutable
```

The only way through is to delete the workload and let Helm recreate it
(safe for stateless workloads, a real outage window for everything else). The
same applies to renaming a key under `workloads`: `web` → `frontend` orphans
the old workload and creates a new one.

Adopting a workload that another chart already manages hits the same wall
whenever the two selectors differ — no chart can adopt an arbitrary selector.

Changing `kind` on an installed entry (`Deployment`, `StatefulSet`, `DaemonSet`) is not an
edit either: the old workload is deleted and the new one created, and for a
moment the pods of both match the same selector and the same Service. A
StatefulSet adds its own immutable fields: `volumeClaimTemplates`,
`podManagementPolicy` and `serviceName` (see
[Stateful workloads](#stateful-workloads-kind-statefulset)).

## Stateful workloads: `kind: StatefulSet`

A database, a search engine or a message broker keeps state per pod. A
`workloads` entry with `kind: StatefulSet` renders a StatefulSet: each pod has
a stable name (`<fullname>-<key>-0`, `-1`, …) and, for each
`volumeClaimTemplates` entry, a claim of its own that follows it across
restarts. The rest of the entry (image, config, Service, HPA/KEDA, PDB,
NetworkPolicy, hooks and cronJobs) works as on a Deployment. See
[ADR 0020](docs/adr/0020-a-workload-kind-on-the-deployments-entry.md).

```yaml
workloads:
  search:
    kind: StatefulSet
    image: docker.elastic.co/elasticsearch/elasticsearch:8.15.0
    replicaCount: 1
    service:
      port: 9200
      targetPort: 9200
    volumeMounts:
      - name: data
        mountPath: /usr/share/elasticsearch/data
    volumeClaimTemplates:
      - name: data                    # claim data-<fullname>-search-0
        size: 10Gi
        storageClassName: standard-rwo
```

- **Headless Service.** Every StatefulSet gets `<fullname>-<key>-headless`
  (`clusterIP: None`, `publishNotReadyAddresses: true`), even with
  `service.enabled: false`: the pods resolve as
  `<pod>.<fullname>-<key>-headless`, for peer discovery. Routes and the
  Ingress keep pointing to the normal Service. It carries the `service` ports,
  which only name its SRV records: with `service.enabled: false` they are the
  primary port's defaults (80, `http`) unless `service` declares others, and
  it takes the common annotations only, never `service.annotations`, which
  target the normal Service (external-dns, a cloud load balancer).
- **The claims outlive the release.** `persistentVolumeClaimRetentionPolicy`
  defaults to `Retain` on deletion and on scale-down, and the claims are not
  in the manifest: neither `helm uninstall` nor an Argo CD prune deletes them.
  Delete them by hand when the data is no longer wanted.
- **One claim per pod, not one per StatefulSet.** Pods do not share a claim.
  A volume shared between pods needs `ReadWriteMany` (Filestore, EFS, Azure
  Files: rarely a cluster's default class): create the claim outside the chart
  and mount it with `volumes[].persistentVolumeClaim.claimName`.
- **A cloud block disk lives in one zone.** The pod stays in the zone where its
  claim was created. Use a StorageClass with
  `volumeBindingMode: WaitForFirstConsumer`, or the disk can be created in a
  zone where the pod cannot be scheduled.
- **`volumeClaimTemplates` is immutable.** Changing a size, a storage class or
  a label fails the upgrade. The way through keeps the pods and their claims:

  ```bash
  kubectl delete sts <fullname>-<key> --cascade=orphan
  helm upgrade ...   # or sync: the StatefulSet is recreated and adopts the pods
  ```

  The existing claims keep their old spec; growing one means editing the claim
  itself, when its StorageClass allows volume expansion. For the same reason
  the claims carry only the selector labels and their own `labels` and
  `annotations`, never `helm.sh/chart` or `global.commonLabels`.
- **Name.** A StatefulSet's `<fullname>-<key>` is at most 52 characters: each
  pod carries `controller-revision-hash: <name>-<hash>`, and a label value
  holds 63. A longer name fails the render.
- **Fields of one kind only.** `strategy` and `progressDeadlineSeconds` belong
  to a Deployment; `podManagementPolicy`, `volumeClaimTemplates` and
  `persistentVolumeClaimRetentionPolicy` to a StatefulSet; `updateStrategy` to
  a StatefulSet (`rollingUpdate.partition`) or a DaemonSet
  (`rollingUpdate.maxUnavailable`, `maxSurge`). The schema rejects them on the
  other kinds.

## One pod per node: `kind: DaemonSet`

A log collector, a metrics agent or a node cache runs once on every node. A
`workloads` entry with `kind: DaemonSet` renders a DaemonSet; the rest of the
entry (image, config, Service, NetworkPolicy, hooks and cronJobs) works as on
a Deployment. See
[ADR 0020](docs/adr/0020-a-workload-kind-on-the-deployments-entry.md).

```yaml
workloads:
  logs:
    kind: DaemonSet
    image: fluent/fluent-bit:3.2.0
    service:
      enabled: false                  # an agent that serves no port
    updateStrategy:
      rollingUpdate:
        maxUnavailable: "10%"
    tolerations:
      - operator: Exists              # tainted nodes too
    volumeMounts:
      - name: varlog
        mountPath: /var/log
        readOnly: true
    volumes:
      - name: varlog
        hostPath:
          path: /var/log
```

- **Eligible nodes.** `nodeSelector`, `affinity.nodeAffinity` and
  `tolerations` decide which nodes get a pod.
- **The pod count follows the nodes.** `replicaCount`, `autoscaling`, `keda`,
  `pdb` and `topologySpreadConstraints` are rejected: there is no count to
  own, and `kubectl drain` does not evict DaemonSet pods.
- **Rollout.** `updateStrategy.type` is `RollingUpdate` or `OnDelete`. Under
  `rollingUpdate`, exactly one of `maxUnavailable` (default 1) and `maxSurge`
  (default 0) is non-zero, a count or a percentage of the nodes. To start the
  new pod before the old one stops, set `maxUnavailable: 0` beside `maxSurge`.
- **The Service** is rendered by default and reaches a pod on any node, not
  the caller's.
- **No host namespaces.** `hostNetwork`, `hostPID` and `hostPort` are not
  available, so an agent that needs them, as node exporters usually do, is not
  fully covered.

## Example: Multi-workload with inherited hooks/cronJobs

```yaml
workloads:
  backend:
    image: myapp/backend:v2.0
    replicaCount: 2
    configMap:
      DB_HOST: postgres.db.svc
    secret:
      DB_PASSWORD: supersecret
    serviceAccount:
      create: true
    # Hooks inside workload - inherit image, configMap, secret, SA.
    # A pre-* or post-delete hook works with a chart-created SA too: the chart
    # emits a hook copy <sa>-hook and the hook runs as it (ADR 0011), since
    # normal resources are created after hooks. An identity keyed on the SA
    # name (Workload Identity, IRSA) does not reach the copy.
    hooks:
      pre-upgrade:
        migrate:
          command: ["./migrate.sh"]
    # CronJobs inside workload - inherit everything from parent
    cronJobs:
      backup:
        schedule: "0 2 * * *"
        command: ["./backup.sh"]

  worker:
    image: myapp/backend:v2.0 # same image as backend, different entrypoint
    command: ["python", "-m", "app.worker"]
    args: ["--concurrency", "5"]
    service:
      enabled: false # Workers don't need a service

# Root-level hooks (standalone, must specify image or fromWorkload)
hooks:
  post-upgrade:
    notify:
      image: curlimages/curl:latest
      command: ["curl", "-X", "POST", "https://hooks.slack.com/..."]

# Ingress routes to specific workloads
ingress:
  enabled: true
  hosts:
    - host: api.example.com
      workload: backend
      paths:
        - path: /
```

## Reading an ExternalSecret from a hook

An ExternalSecret is a normal resource, so Helm applies it *after* the `pre-*`
hooks: a migration hook that reads the Secret it produces waits for a Secret
nothing has created yet, on the first install and on the upgrade that adds it.
Under Argo CD, which maps `pre-install` and `pre-upgrade` to `PreSync`, the sync
never gets past it. A `post-delete` hook has the same problem from the other
end: it runs after the ExternalSecret and its Secret are gone.

Reference the Secret by its **`externalSecrets` key**, never by the name it
produces:

```yaml
externalSecrets:
  app-env:
    secretstore: { kind: ClusterSecretStore, name: my-store }
    data:
      - { secretkey: PASSWORD, remote: { key: app, property: password } }

workloads:
  app:
    image: myapp:v1
    externalSecrets:
      - name: app-env                 # envFrom source
      # - name: app-conf
      #   mountPath: /etc/app         # or a read-only volume
    hooks:
      pre-upgrade:
        migrate:                      # inherits the list
          command: ["./migrate.sh"]
```

For every key a `pre-*` or `post-delete` hook references, the chart renders a
hook-prerequisite copy of the ExternalSecret — same spec, its own Secret
`<target>-hook`, owned by the copy and gone with it — and the hook reads that
one. The workload, its cronjobs and every other hook read the real Secret, a
`pre-delete` hook included: it runs before Helm deletes anything. A workload's hooks and
cronjobs inherit its list; a job's own `externalSecrets` (`[]` included)
replaces it. Root-level hooks and cronjobs declare their own.

`envFromSecrets: [<release>-global-chart-app-env]` still works, but gets no
copy and does **not** protect the first install.

When the store cannot deliver, the two runtimes differ. **Helm** does not wait
for custom resources, so it starts the Job at once; the pod stays in
`CreateContainerConfigError` (envFrom) or `ContainerCreating` (volume) and never
reaches `Failed`, so `backoffLimit` does not bound it: `--timeout` (default 5m)
and the hook's own `activeDeadlineSeconds` do. **Argo CD** checks the copy's health
before the next wave and fails the sync as soon as it reports `Ready=False` —
a transient provider error during the hook phase fails the sync.

The copies delete themselves when the attempt fails, too (`hook-failed`), so a
`syncPolicy.retry` attempt does not find the previous copy's Secret still in
place. One race remains: with `PrunePropagationPolicy=background` and a retry
faster than the garbage collector, the retry can still fail once with
`secrets "<target>-hook" already exists`. Argo CD's default foreground
propagation does not have it.

See [ADR 0007](docs/adr/0007-hook-prerequisite-externalsecret-copy.md) and
[ADR 0015](docs/adr/0015-hook-prerequisite-copies-delete-themselves-on-failure.md).

## Rolling the pods on an ExternalSecret change

A workload that references `externalSecrets` carries a
`checksum/external-secrets` pod annotation: the sha256 of the rendered specs of
the entries it references, in list order. A change to `target.template`, to
`remote.key`/`property` or to the list rolls its pods, as `checksum/secret` does
for `secret`. It hashes the spec, not the values, so it does **not** cover a new
version of the value in the external store, nor the window in which the new
pods may start before ESO has rewritten the Secret, nor a `target.immutable:
true` Secret, which ESO cannot update in place. `podAnnotations` overrides it
like the other checksums; hooks and cronjobs get none, since their pods are
created on every run.

The first two need a controller that watches the Secret itself. With
[Stakater Reloader](https://github.com/stakater/Reloader) installed, opt in per
workload:

```yaml
workloads:
  app:
    image: myapp:v1
    externalSecrets:
      - name: app-env
    reloader:
      externalSecrets: true
```

The workload's metadata gets `secret.reloader.stakater.com/reload` with the
target of every referenced entry, env and mounted alike, read from the same
resolver as the pod wiring — never hardcode a generated name. A reload list you
set yourself, in `annotations`, `global.commonAnnotations` or both, is merged
with it entry by entry, duplicates removed. The field fails the render when the workload references
no `externalSecrets`, and does nothing without Reloader. Hooks and cronjobs are
not covered (ADR 0016).

- After a spec change the pods roll twice, on purpose: the checksum rolls them,
  then Reloader rolls them again once ESO has rewritten the Secret. The second
  rollout closes the race.
- Under Argo CD or Flux, run Reloader with `--reload-strategy=annotations`: the
  default `env-vars` strategy edits the pod template, which the GitOps
  controller then reports as drift and reverts.
- A `target.immutable` or `refreshPolicy: CreatedOnce` target stays in the list,
  but ESO never rewrites it, so Reloader never fires for it.

## Running a hook as an `rbacs.roles` ServiceAccount

An `rbacs.roles` entry renders a ServiceAccount, a Role and a RoleBinding. All
three are normal resources, so a `pre-*` hook running as that ServiceAccount
starts before any of them exists, and a `post-delete` hook starts after they are
gone. On a first install, or on the first Argo CD sync, the pod never schedules.
With a pre-existing SA, the pod runs without the Role's rules.

Point the hook at the entry's ServiceAccount by name; nothing else changes:

```yaml
rbacs:
  roles:
    - name: scale-hooks
      serviceAccount: { name: scale-hooks }
      rules:
        - apiGroups: ["apps"]
          resources: ["deployments", "deployments/scale"]
          verbs: ["get", "patch"]

workloads:
  app:
    image: myapp:v1
    hooks:
      pre-upgrade:
        scale-down:
          image: bitnami/kubectl:1.30
          serviceAccountName: scale-hooks
          command: ["kubectl", "scale", "deployment/app", "--replicas=0"]
```

For every entry whose ServiceAccount a `pre-*` or `post-delete` hook runs as,
the chart also renders hook copies under their own names: the Role
`scale-hooks-hook` and the RoleBinding `scale-hooks-rolebinding-hook`. The copies
are deleted once the hook phase succeeds. Which ServiceAccount the hook runs as
depends on the entry:

- **The entry creates the SA** (the default). The chart copies the SA as
  `scale-hooks-hook`, and the hook runs as the copy. An identity bound to the SA
  name, such as GCP Workload Identity or AWS IRSA, does not reach the copy.
- **The entry binds an existing SA** (`create: false`). The hook keeps that SA,
  and only the Role and the RoleBinding are copied. Use this form to keep a
  Workload Identity: create the SA outside the release.

Hooks in other phases run as the real ServiceAccount: `post-upgrade`, say, and
`pre-delete`, which runs before Helm deletes anything. A `pre-rollback` hook gets
the copies, as a `pre-upgrade` one does: the revision it rolls back to may be the
one that adds the entry.

See [ADR 0010](docs/adr/0010-hook-prerequisite-rbac-copy.md).

## Several HTTPRoutes in one release

A rule of an HTTPRoute cannot match on hostname, so two hostnames that must
reach different workloads, or attach to different Gateways, need two routes.
`httpRoutes` is a map: one HTTPRoute per entry, named `<fullname>-<key>`, with
the fields of `httpRoute` minus `enabled` (an entry present is a route
rendered). `httpRoute` stays the shorthand for one route and coexists with the
map, and both coexist with `ingress`.

```yaml
httpRoute:
  enabled: true
  parentRefs: [{ name: shared-gateway, namespace: envoy-gateway-system }]
  hostnames: [app.example.com]
  rules:
    - backendRefs: [{ workload: nginx }]

httpRoutes:
  traccar-web:
    parentRefs: [{ name: shared-gateway, namespace: envoy-gateway-system }]
    hostnames: [traccar.example.com]
    rules:
      - backendRefs: [{ workload: traccar }]
```

## Moving from an Ingress to the Gateway API

`ingress`, `httpRoute` and `httpRoutes` render together, even with the same
hostname on more than one of them. The chart does not pick a winner: DNS decides
which one gets the traffic. That allows a move without downtime:

1. Add the HTTPRoute and leave `ingress` as it is.
2. Test the route on the Gateway's address, before any DNS change:
   `curl --resolve app.example.com:443:<gateway-ip> https://app.example.com/`.
3. Move the DNS record to the Gateway. Moving it back is the rollback.
4. Once the move has held, remove the host from `ingress.hosts` and
   `ingress.tls`, or set `ingress.enabled: false` when it was the last one.

A hostname that cannot move stays on the Ingress for as long as it needs to.

**With external-dns** watching both kinds, annotations move the record while
the Ingress keeps serving the host. Removing the host from the Ingress would
move it too, but clients with the old record cached would reach an ingress
controller that no longer serves it.

- At step 1, set `external-dns.kubernetes.io/controller: ignore` in the route's
  `annotations`. Without it the record normally stays with the Ingress, which
  acquired it first, but it can move at once when one load balancer publishes
  an IP and the other a hostname. The annotation covers the whole route: to move
  one hostname at a time, give each its own `httpRoutes` entry.
- Step 3 takes two upgrades, with an external-dns sync between them. In a single
  one, a sync that runs halfway can find the host on neither side and delete the
  record.
  1. Remove the annotation from the route. Both sides now declare the host.
  2. Set two in `ingress.annotations`:
     `external-dns.kubernetes.io/ingress-hostname-source: annotation-only`, and
     `external-dns.kubernetes.io/hostname` with a comma-separated list of the
     hosts whose record stays on the Ingress; omit it when none does. The list
     is not read when external-dns runs with `--ignore-hostname-annotation`.
- To roll back, undo the two upgrades in reverse order: the Ingress annotations
  first, then `ignore` on the route. Wait for the record's TTL before step 4.

This procedure comes from the documentation and source of external-dns and has
not been tested against a running one: try it on a hostname that can fail.
Releases of external-dns before v0.22.0 use the prefix
`external-dns.alpha.kubernetes.io`. See its
[annotations](https://github.com/kubernetes-sigs/external-dns/blob/master/docs/annotations/annotations.md)
and [FAQ](https://github.com/kubernetes-sigs/external-dns/blob/master/docs/faq.md).

## Protecting an HTTPRoute with Envoy Basic Auth

`httpRoute.basicAuth` defaults to `{enabled: false, username: admin}`. Each
`httpRoutes.<key>` entry accepts the same optional block, independently.
Enabling it creates an Envoy `gateway.envoyproxy.io/v1alpha1` SecurityPolicy
named exactly like the route, targeting only that HTTPRoute, and an `Opaque`
Secret in the route's namespace named `<routeName>-basic-auth`, never
truncated; use that name in Argo CD. There is no Gateway-wide policy.

For a dev route to an existing Service `web` on port 80:

```yaml
fullnameOverride: dev
httpRoute:
  enabled: true
  basicAuth:
    enabled: true
    username: admin   # default; letters, digits, underscores and hyphens only
  parentRefs:
    - name: shared-gateway
      namespace: envoy-gateway-system
      sectionName: https
  hostnames: [dev.example.com]
  rules:
    - backendRefs:
        - service: {name: web, port: 80}
```

This creates HTTPRoute `dev`, SecurityPolicy `dev` and Secret `dev-basic-auth`.
Envoy Gateway and its SecurityPolicy CRD must already be installed. An offline
render also needs `--api-versions gateway.envoyproxy.io/v1alpha1/SecurityPolicy`
and `--api-versions gateway.networking.k8s.io/v1/HTTPRoute`.

**Use HTTPS only.** The platform must configure the Gateway's HTTPS listener,
certificate and route attachment permissions. `sectionName` selects a listener;
the chart neither creates it nor guarantees that it exists or uses TLS.
Authentication covers every path of this HTTPRoute, including health endpoints:
there is no health-path exception. Other routes are not protected, including
routes on the same Gateway. Audit overlapping hostname/path routes: an
unprotected route to the same backend can bypass this protection.

### Preserve the credential tuple with Argo CD before the first sync

The password is deliberately a new random 32-character alphanumeric string on
**every render**. There is no Job, ExternalSecret or `lookup` to retain it, and
no password value to set. Stable credentials are supported only with the Argo CD
configuration below; direct Helm upgrades rotate them.

Before the first sync, add both settings to the **Application**, not the chart
values. For this example the Application deploys into namespace `dev`; replace
that namespace with the actual destination namespace. Keep any existing sync
options and add one narrowly scoped entry per enabled route's actual Secret:

```yaml
spec:
  ignoreDifferences:
    - group: ''
      kind: Secret
      name: dev-basic-auth
      namespace: dev
      jsonPointers:
        - /data
  syncPolicy:
    syncOptions:
      - RespectIgnoreDifferences=true
```

`ignoreDifferences` alone hides the diff but does not preserve data during sync.
With both settings, Argo CD creates the initial data when the Secret is absent,
then preserves the existing **whole `/data`** on later syncs. It contains the
credential tuple `username`, `password`, and `.htpasswd`; ignoring just the
password would leave the hash inconsistent. `.htpasswd` decodes to
`<username>:{SHA}<base64(SHA1(password))>`. The username defaults to `admin`;
once live data exists, **username edits in values are ignored too**.

This intentionally ignores all `/data` drift, including manual edits or
corruption; Argo CD will not repair it. Secret deletion, pruning or recreation
rotates the credentials. For manual rotation, plan an outage and deliberately
recreate the Secret through Argo CD so the whole tuple is regenerated atomically;
never edit only one key. Do not use force/replace as a routine sync workaround:
replacement can discard the preserved credentials.

The password is plaintext-readable in the Secret, rendered manifests and
render/repo-server caches: Kubernetes Secret base64 is **not encryption**.
Restrict Secret and cache access, do not commit rendered credentials, and do not
put passwords in values. Read the password locally with an explicitly selected
cluster context (the username is stored in the same Secret):

```bash
kubectl --context <context> --namespace dev get secret dev-basic-auth \
  -o jsonpath='{.data.password}' | base64 --decode
```

The SHA-1 htpasswd format is required by [Envoy Basic Auth](https://gateway.envoyproxy.io/docs/tasks/security/basic-auth/),
not a recommendation for general password storage. The credential preservation
behavior is documented in [Argo CD's sync options](https://argo-cd.readthedocs.io/en/latest/user-guide/sync-options/#respect-ignore-differences-configs).

## Protecting an HTTPRoute with Envoy JWT authentication

`httpRoute.jwt` defaults to `{enabled: false, providers: []}`; each
`httpRoutes.<key>` entry accepts the same optional block, independently.
Enabling it creates an Envoy `gateway.envoyproxy.io/v1alpha1` SecurityPolicy
named exactly like the route, targeting only that HTTPRoute, with `providers`
rendered verbatim as `spec.jwt.providers` (Envoy Gateway's JWTProvider). It
creates no Secret, and nothing in it is random: no Argo CD setting is needed.

Behind an identity-aware proxy that signs each request with a JWT in its own
header, the policy makes Envoy verify that token on the route, so a request
that reaches the Gateway without the proxy is refused:

```yaml
httpRoute:
  enabled: true
  jwt:
    enabled: true
    providers:
      - name: idp
        issuer: https://idp.example.com
        audiences: [app]
        remoteJWKS:
          uri: https://idp.example.com/certs
        extractFrom:
          headers:
            - name: X-Jwt-Assertion
  parentRefs:
    - name: shared-gateway
      namespace: envoy-gateway-system
      sectionName: https
  hostnames: [app.example.com]
  rules:
    - backendRefs:
        - service: {name: web, port: 80}
```

Rendering the policy from the route's own entry keeps it on the route: a
policy written by hand targets the route by name, and once that name changes
(a release rename, a move to `httpRoutes`, `nameOverride`) it protects nothing,
with no error anywhere.

Each provider takes `name` and exactly one of `remoteJWKS` and `localJWKS`,
as Envoy Gateway requires. The chart is stricter than Envoy Gateway in four
places. `issuer` and `audiences` (1 to 8) are required too, and neither takes
an empty string: without an audience, a token the same identity provider
issued for another application passes. `name` is a Kubernetes qualified name
of at most 63 characters, where Envoy takes any 1 to 253. `optional` and
`failOpen` are not offered: both let an unauthenticated request through. And
the render fails on:

- `jwt.enabled: true` with no provider;
- two providers of one `name`: the API server accepts them, and Envoy Gateway
  drops the policy;
- `jwt` and `basicAuth` both enabled on one route: Envoy runs both filters, and
  by default both read the `Authorization` header, so no request passes.

The same CRD guard as Basic Auth applies: Envoy Gateway's SecurityPolicy CRD
must be installed, and an offline render needs `--api-versions
gateway.envoyproxy.io/v1alpha1/SecurityPolicy`. The policy binds the check to
the route only: keeping clients from reaching the Gateway directly (a source
allow-list, a tunnel) is the Gateway's concern.

## Exposing a TCP or UDP port through a Gateway

`tcpRoutes` and `udpRoutes` are maps: one TCPRoute (or UDPRoute) per entry,
named `<fullname>-<key>`, so a release can attach to several Gateways and
listeners. An entry present is a route rendered. They coexist with `ingress`
and `httpRoute`; as with `httpRoute`, the chart does not create Gateways or
listeners. Here the web UI of Traccar goes through `httpRoute` on a proxied
Gateway, and the GPS trackers' binary protocol through a TCPRoute on another:

```yaml
workloads:
  traccar:
    service:
      port: 8082          # web UI and API
      portName: http
      extraPorts:
        - name: teltonika
          port: 5027
          targetPort: 5027

httpRoute:
  enabled: true
  parentRefs: [{ name: shared-gateway, namespace: envoy-gateway-system }]
  hostnames: [traccar.example.com]
  rules:
    - backendRefs: [{ workload: traccar }]

tcpRoutes:
  gps:
    parentRefs:
      - name: direct-gateway
        namespace: envoy-gateway-system
        sectionName: gps-5027   # one TCP listener per port on the Gateway
    rules:
      - backendRefs:
          - workload: traccar
            portName: teltonika
```

`portName` names a port of the workload's Service, `service.portName` or a
`service.extraPorts[].name`, and works the same in `ingress.hosts[]` and
`httpRoute` backendRefs; omitted, the backend is the primary port. The render
fails on a name the Service lacks, on `portName` next to `service:`, and on a
port whose protocol is not the one the route forwards: TCP for ingress,
`httpRoute` and `tcpRoutes`, UDP for `udpRoutes`. Kubernetes would accept the
route, and the traffic would never arrive.

`httpRoute` is guarded the same way: the render fails unless the cluster serves
`gateway.networking.k8s.io/v1` HTTPRoute (Gateway API v1.0.0 or later), and an
offline render needs `--api-versions gateway.networking.k8s.io/v1/HTTPRoute`.
Argo CD passes the destination cluster's API versions, kinds included, so an
Argo CD Application needs no API-version flag; a pre-render in CI does need it.
Basic Auth still requires the Application's credential-preservation settings
[above](#preserve-the-credential-tuple-with-argo-cd-before-the-first-sync).

Only `gateway.networking.k8s.io/v1` is rendered. TCPRoute and UDPRoute reach it
in **Gateway API v1.6.0**, in the standard and experimental channels alike; up to
v1.5 they are `v1alpha2`, experimental only. The render fails unless the cluster
serves `v1` for each kind the release uses. Check with
`kubectl get crd tcproutes.gateway.networking.k8s.io -o jsonpath='{.spec.versions[*].name}'`.
An offline render (`helm template`, a GitOps pre-render) needs
`--api-versions gateway.networking.k8s.io/v1/TCPRoute` and/or
`--api-versions gateway.networking.k8s.io/v1/UDPRoute`.

## NetworkPolicies beyond one workload

`workloads.<name>.networkPolicy` always selects that workload's own pods.
`networkPolicies` is a map of policies whose selector you write: one
NetworkPolicy per entry, named `<fullname>-<key>`, for a default deny, for
several workloads at once, or for the pods of hooks and cronjobs. Policies add
up: a pod may do what any policy that selects it allows.

```yaml
networkPolicies:
  default-deny:
    podSelector: {}            # every pod of the namespace
    policyTypes: [Ingress]     # listed with no rules: denied

workloads:
  web:
    image: nginx:1.25
    networkPolicy:             # and what web accepts
      enabled: true
      ingress:
        - from:
            - namespaceSelector:
                matchLabels:
                  kubernetes.io/metadata.name: ingress-nginx
```

An entry present is a policy rendered: there is no `enabled` flag, and a null
entry renders nothing. `podSelector` and `policyTypes` are required, and
`policyTypes` is never derived from the rules, as a workload's is when unset. The
render fails on rules of a direction a set `policyTypes` does not list, on a
workload's `networkPolicy` too: Kubernetes would ignore them. It also fails on a
key equal to a workload whose own NetworkPolicy renders: both would have one
name.

Before denying traffic by default:

- **`podSelector: {}` selects every pod of the namespace**, those the release
  does not own included. In a shared namespace, select the release's pods by
  label instead. The pods of its cronjobs never carry `app.kubernetes.io/name`
  and `app.kubernetes.io/instance`, those of its hooks only when
  `global.commonLabels` sets them: select both by `app.kubernetes.io/component`
  (`<workload>-hook` and `<workload>-cron`, `hook` and `cron` at the root) or by
  a label of `global.commonLabels`.
- **Hooks run under a different set of policies than the workloads.** A
  `pre-install` hook runs before the release's policies exist. A `pre-upgrade`
  hook runs under those of the previous release: when that release denies
  egress, a migration reaches neither DNS nor its database unless a policy
  already installed allows it. Release the allow rule before the hook that
  needs it. Do not take one green run as proof: some network plugins apply a
  policy a moment after the pod starts, so a quick hook can get through.
- **A default deny on ingress also blocks `helm test`**: its connection pod
  calls the first workload's Service, and needs a policy that lets it in. The
  pod carries the release's `app.kubernetes.io/name` and
  `app.kubernetes.io/instance` labels. A default deny on egress that selects it
  blocks it too.

The cluster's network plugin enforces the policies: without one that supports
NetworkPolicy, they are stored and do nothing.

## Exposing one port outside the Gateway

`workloads.<name>.extraServices` is a map of *extra Services* over the
workload's pods, each with its own `type`, `annotations` and `ports`. It is for
a port that must be exposed differently from the rest. STUN answers with the
address it sees, and a controller that proxies UDP (Envoy Gateway does) shows it
the Gateway's; with a controller that keeps the client's IP and port,
`udpRoutes` is enough.

```yaml
workloads:
  relay:
    service:
      port: 8080            # HTTP, ClusterIP, behind an httpRoute
    extraServices:
      stun:                 # Service <workload fullname>-stun
        type: LoadBalancer
        externalTrafficPolicy: Local   # Cluster would hide the client's IP and port
        loadBalancerSourceRanges: [198.51.100.0/24]
        ports:
          - name: stun
            port: 3478
            targetPort: 3478
            protocol: UDP
```

It renders with `service.enabled: false` too, and an Ingress or a route cannot
name it as a backend. `name` replaces the generated name verbatim, for a client
that needs an exact host. A numeric `targetPort` is declared on the container.
`externalTrafficPolicy` (NodePort or LoadBalancer), `loadBalancerIP` and
`loadBalancerSourceRanges` (LoadBalancer) work on `service` as well, and fail
the render on any other type. A source range with bits set past its prefix
length (`198.51.100.7/24`) fails too, naming the network address. Kubernetes deprecated `loadBalancerIP` in 1.24:
some providers want an annotation instead.

## Local development

```bash
# Show all available commands
make help

# Run full pipeline: lint, template rules, doc pointers, shell pipes, glossary, unit tests, bad-values, scenario coverage, null sweep, generate, kubeconform, kube-linter
make all

# Individual targets
make lint-chart            # Lint every scenario in TEST_CASES (see the Makefile)
make lint-docs             # Check that every file a document or a comment points at exists
make unit-test             # Run the helm-unittest suites via Docker
make validate-bad-values   # Verify schema rejects invalid values
make null-sweep-preflight  # Check schema/helper contracts without the mutation renders
make null-sweep            # Run preflight, then null and wrong-type mutation renders
make generate-templates    # Render manifests for visual inspection
make kubeconform           # Validate manifests against the pinned K8s schema
make kube-linter           # Lint manifests (addAllBuiltIn)
make generate-docs         # Regenerate helm-docs

# End-to-end install test on a throwaway kind cluster (never touches your kubectl context)
make e2e                   # install + upgrade + uninstall, asserts the hook lifecycle
make kind-delete           # tear the cluster down

# Install a test scenario to a cluster
make install SCENARIO=test01

# Render a single template for debugging
make render VALUES=tests/test01/values.01.yaml TEMPLATE=workload.yaml

# The same values file on a base ref and on the working tree, diffed (errors too)
make render VALUES=tests/bad-values/skip-schema/<fixture>.yaml BASE=main SKIP_SCHEMA=1

# Prove a rename or refactor changes no manifest: every scenario, against a base ref
make render-diff BASE=main
```

## Testing & CI

The chart has multiple layers of testing:

- **Lint scenarios** (`make lint-chart`): Runs `helm lint --strict` across every scenario in `tests/` and every example in `docs/values-authors/examples/` (the `TEST_CASES` list in the `Makefile`).
- **Unit tests** (`make unit-test`): helm-unittest suites in `charts/global-chart/tests/` (one `*_test.yaml` per template), including negative `failedTemplate` tests.
- **Schema validation** (`make validate-bad-values`): Verifies every fixture in `tests/bad-values/` is rejected, and by the right mechanism. The directory is the declaration: a file in `schema/` must be rejected by `values.schema.json` (the target asserts Helm's schema error message) and render under `--skip-schema-validation` (issue #336), a file in `fail/` by a template `fail` and *not* by the schema, and a file in `skip-schema/` by the schema *and*, under `--skip-schema-validation`, by the template `fail` the schema shadows (a *backstop guard*: the only protection left on that way out). A file in `skip-schema-render/` is rejected by the schema too, but carries a null the templates read as unset: under `--skip-schema-validation` it must render exactly as the same file with its null map values removed (`null-sweep.py --render-as-unset`, issue #292); a map the removal empties stays `{}`, except a surface a job inherits through `isSetPassthrough` (`nodeSelector`, `affinity`, …), which is left out, as the templates read it (issue #294). It holds the shapes the schema keeps out of every scenario, so `make null-sweep` never reaches them: a probe with `exec` set and `httpGet: null`, a field of the other workload kind set to null, `rollingUpdate: null` beside `OnDelete`, `portName` beside `service: null`. `helm lint` must also reject each null by its own pointer, so a file the schema rejects for another reason does not pass. Without the split, a schema hole covered by a `fail` is invisible. Every `fail/` and `skip-schema/` fixture carries one or more `# Expected fail substring: "…"` lines, and each must appear in the error, so a fixture rejected by the wrong `fail` does not pass. helm-unittest cannot skip the schema, so a backstop guard is tested in `skip-schema/`, never in a suite. `tests/bad-values/check-closure-coverage.py` then checks that every closed object in the schema has a fixture of its own in `schema/` or `skip-schema/`, linked by a `# covers: <pointer>` line, and that the fixture stops being rejected once that closure is removed — so closing an object without testing it, or with a fixture that tests something else, fails here.
- **Scenario coverage** (`make scenario-coverage`): Every map or list node `values.schema.json` declares, and every node the bound sweep has candidates for, is set by a `TEST_CASES` scenario, and every type a node accepts beside another (an `imagePullSecrets` item, a map or a string) is used by one, so the checks that run over the scenarios see it. The gaps of the day the check arrived sit in `tests/scenario-coverage-baseline.txt`: a new one fails, and the file only shrinks.
- **Null-sweep preflight** (`make null-sweep-preflight`): Checks the contracts before mutation rendering: `valuesShape` reads exactly the schema's non-null types, every list in `nullItemFields` is a list of maps in `valuesShape`, and every pod-spec owner `podSpecOwners` discovers in a scenario has a pod spec in `valuesShape`. It uses scratch-only Helm renders to extract the helpers and discover owners, checking neither real-chart baselines nor mutated manifests. The implementation lives in `tests/bad-values/null_preflight.py`; `null-sweep.py --preflight-only` runs this check alone. It is in `make check` and has its own CI step; the full sweep remains outside `make check`.

  Preflight benchmark (#267): three complete standalone processes over all **34 scenarios**, including scratch setup and cleanup, took **1.781 s, 1.707 s, 1.721 s** (median **1.721 s**). This meets the **≤5 s** budget, so `null-sweep-preflight` joins `make check` and CI. Command: `python3 tests/bad-values/null-sweep.py --preflight-only charts/global-chart $(make -s scenarios)`. Tested at `d8bf9b89c0faa7537190821a614d11867153807b` with the uncommitted #267 implementation (initial working tree clean); Linux `7.0.14-linuxkit`, aarch64, Apple CPU (7 exposed cores; model unavailable), Python **3.11.2**, Helm **v4.3.1+gc0d08d0**. Timings are environment-specific, not a portable performance guarantee.

- **Null and wrong-type sweep** (`make null-sweep`, in `make all` and CI): Runs the same preflight first, then renders real-chart baselines and every scenario with each values node nulled and each map or list given the wrong type, under `--skip-schema-validation`. A null map value must match the same key removed, save the classes `CODING_STANDARDS.md` names (*A null means one thing per kind of node*, issue #294); any other mutation must fail naming its values path, or render with no more null-looking lines (`<nil>`, a `- null` item, an empty `name:`) than the scenario itself; a wrong type at a node in `valuesShape` must fail through `validateValueTypes`. Preflight checks the contracts; only the full sweep tests those mutated renders.

- **Bound sweep** (`make bound-sweep`, run before `make e2e`): The schema must be no looser than the API server on a field it mirrors (issue #226). Every scalar a `TEST_CASES` scenario sets is given, in turn, the values the API server is likely to refuse: an integer its `minimum` and `maximum`, plus 2³¹-1 and 2³¹ when no `maximum` is declared; a string the candidates `tests/bad-values/bound-sweep.py` lists for its `pattern` or `maxLength`. Each one the schema accepts goes to the kind API server as a server-side dry run, and a refusal fails. Every `pattern` and `maxLength` of the schema has an entry in that table, `None` when it mirrors no API bound. A self-test puts back the pre-#225 PDB pattern and must find `"150%"`.
- **API verdict** (`make api-verdict`, run before `make e2e`): What the API server does with each `tests/bad-values/schema/` fixture is recorded in the fixture (issue #287). `tests/bad-values/api-verdict.py` renders it with `--skip-schema-validation` and sends it to the kind API server as a server-side dry run with strict field validation. A fixture the API server rejects carries one or more `# API rejects: "<substring>"` lines, each found in the error, so a rejection for an unrelated reason does not pass. One it accepts, an empty render included, carries `# API accepts: <category>: <reason>`: `dropped` (the key never reaches the manifest), `chart-rule` (the rule is the chart's own), `silent-misrender` (a valid but wrong manifest, such as a hook weight `"010"` rendered `8`) or `stricter` (deliberately stricter than the API server). A fixture with a `# naming key: <schema pointer>` line must be rejected: a *naming key* rejects only what could never be applied (`GLOSSARY.md`). Every naming key of the schema (a `propertyNames`, a list item's `name` under a `$ref`, or a name override: ADR 0008) is marked by at least one fixture, and a marked pointer that is none fails. The markers are written from a run, and one missing fails with the verdict the cluster gave. A Kubernetes upgrade that loosens a rule turns a `# API rejects:` line red.
- **Schema navigation characterization** (`python3 tests/bad-values/check-schema-navigation.py --self-test`, also in `make lint-checks`): `tests/bad-values/schema_navigation.py` is the one schema walk of null-sweep, bound-sweep and scenario coverage, with two interpretations kept apart: the conservative types null-sweep and coverage read, and the source nodes whose bounds bound-sweep tries. The script pins both, on synthetic schemas and on `values.schema.json`, so a change to either reading, or a schema change that moves a pinned pointer, fails here; a probe breaks the walk once and expects the FAIL.
- **Schema descriptions** (`make schema-descriptions`): Every property `values.schema.json` declares carries a non-empty `description`, the text an IDE or an LLM shows a *values author* where the field is. A property without one fails.
- **Schema bounds** (`make schema-bounds`): Every integer `values.schema.json` accepts has a `maximum` (or a `const` or `enum`), none past ±(2⁵³-1), and a node that also takes the integer as a digit string bounds the digits of its `pattern`. Helm reads a values number as a float64, so a larger integer renders rounded (issue #250); the bound sweep cannot see a missing bound that a template `fail` shadows in every scenario.
- **Release consistency** (`make lint-release`): `Chart.yaml`'s `version` is the CHANGELOG's last dated release while the top section is `[Unreleased]`, and the release that section names in a release PR. chart-releaser publishes whatever `Chart.yaml` carries, CHANGELOG or not. `make release VERSION=x.y.z` makes the release PR's edit, and refuses a version that keeps the major over a `### Removed` section. Templates that call `fail` more often than at the last release's tag need a `**Breaking: …**` entry in `[Unreleased]` (a fail no values that release accepted can reach is not counted: the comment directly before it says why, `not Breaking: <reason>`), and a Breaking entry its *Migration guide from <last release>*. A change to `charts/` or `tests/` since the merge-base with `RELEASE_BASE` (default `origin/main`; untracked files included) needs `[Unreleased]` to differ from the merge-base's: a test-only change is logged too, a dependency bump touches neither directory.
- **Manifest validation** (`make kubeconform`): Validates the generated resources against the schema of the Kubernetes version the kind cluster runs (`KIND_NODE_VERSION` in the `Makefile`), and the CRDs against the datreeio catalog at the commit `CRDS_CATALOG_REF` pins. It is in `make check`: the API server defaults fields the OpenAPI schema requires, so a server-side dry run accepts what kubeconform rejects (issue #282, `onPodConditions[].status`), and only kubeconform sees it.

  Benchmark (#282): `make kubeconform`, `generate-templates` included, took **8.6 s, 5.9 s, 5.9 s** (the first run with a cold Docker cache), beside **49 s** for the rest of `make check`. Tested at `6e5f0c8d8433c85f908f08381a9fa79c957dcfcf`; Linux `7.0.14-linuxkit`, aarch64, Helm **v4.3.1+gc0d08d0**. Timings are environment-specific, not a portable performance guarantee.
- **Best practices** (`make kube-linter`, in `make check`): Lints manifests with `addAllBuiltIn: true` and the exclusions `.kube-linter-config.yaml` gives a reason for. Its checks see what kubeconform and a dry run accept: a probe on a port the container does not declare, a NetworkPolicy peer or an Ingress backend no rendered object matches (#320, caught by CI after the push). A scenario that routes to a Service outside the release says so with `ignore-check.kube-linter.io/dangling-ingress` on its Ingress.

  Benchmark (#320): `make kube-linter`, manifest generation included, took **2.8 s, 2.6 s, 2.5 s**. Tested at `7dd8633b82cd7fe76c10cc0106af0965ec0995f3`; Linux `7.0.14-linuxkit`, aarch64, Helm **v4.3.1+gc0d08d0**. Timings are environment-specific, not a portable performance guarantee.
- **End-to-end** (`make e2e`): Installs `tests/e2e/values.yaml` on a throwaway kind cluster, then upgrades and uninstalls it. This is the only layer that exercises the *runtime* half of the chart — hook ordering, hook weights and `hook-delete-policy` cleanup — which helm-unittest cannot see because it only renders YAML. It uses its own kubeconfig under `.bin/`, so it can never reach a real cluster. `make e2e-argocd` syncs the chart through Argo CD on the same cluster, where hooks follow Argo CD's lifecycle rather than Helm's.

The GitHub Action (`.github/workflows/helm-ci.yml`) executes all steps on pushes and pull requests, pre-pulling Docker images with retry for resilience.

## Test scenarios

The `tests/` directory is the list — `TEST_CASES` in the `Makefile` is what
`make lint-chart` actually walks. This table is here for the intent of each one:

| File                             | Description                                                                               |
| -------------------------------- | ----------------------------------------------------------------------------------------- |
| `test01/values.01.yaml`          | Full kitchen-sink (autoscaling, volumes, secrets, hooks, crons, ingress, ExternalSecrets) |
| `values.02.yaml`                 | Deployment with existing service account                                                  |
| `values.03.yaml`                 | Chart disabled (no output)                                                                |
| `multi-workload.yaml`            | Multi-workload test (frontend, backend, worker, minimal)                                  |
| `workload-hooks-cronjobs.yaml`   | Hooks/CronJobs inside workloads (inheritance test)                                        |
| `hooks-sa-inheritance.yaml`      | Hooks SA inheritance (existing SA, explicit override)                                     |
| `mountedcm*.yaml`                | Mounted config file scenarios                                                             |
| `cron-only.yaml`                 | CronJobs without a workload                                                               |
| `hook-only.yaml`                 | Hooks without a workload                                                                  |
| `externalsecret-only.yaml`       | ExternalSecrets only                                                                      |
| `externalsecret-hooks.yaml`      | ExternalSecrets read by hooks (hook-prerequisite copy) and cronjobs                       |
| `secretstore.yaml`               | Release secret stores (created and bound ServiceAccount) read by ExternalSecrets          |
| `ingress-custom.yaml`            | Ingress with workload reference                                                           |
| `external-ingress.yaml`          | Ingress pointing to external service                                                      |
| `httproute-basic.yaml`           | Gateway API HTTPRoute, plain backend                                                      |
| `httproute-basic-auth.yaml`      | Envoy Basic Auth on `httpRoute` and on an `httpRoutes` entry                              |
| `httproute-jwt.yaml`             | Envoy JWT authentication on `httpRoute` and on an `httpRoutes` entry                      |
| `httproute-canary.yaml`          | HTTPRoute with weighted backends                                                          |
| `httproute-filters.yaml`         | HTTPRoute rule filters                                                                    |
| `httproutes.yaml`                | `httpRoutes` entries next to `httpRoute`, a redirect-only route                           |
| `ingress-with-httproutes.yaml`   | An Ingress next to `httpRoute` and `httpRoutes`, one hostname shared                      |
| `l4routes.yaml`                  | TCPRoute and UDPRoute to named extra ports and a Service, beside an HTTPRoute             |
| `networkpolicies.yaml`           | `networkPolicies`: a default deny of the namespace, beside a workload's own allow rule     |
| `keda.yaml`                      | KEDA ScaledObject and TriggerAuthentication                                               |
| `rbac.yaml`                      | RBAC with roles and service accounts                                                      |
| `rbac-hooks.yaml`                | RBAC roles read by hooks (hook-prerequisite copy, ADR 0010)                               |
| `service-disabled.yaml`          | Deployment with service disabled                                                          |
| `service-extra-ports.yaml`       | Service with extraPorts, and the container ports derived from them                        |
| `common-annotations.yaml`        | `global.commonAnnotations` colliding with per-resource ones — catches a duplicate YAML key                |
| `statefulset.yaml`               | StatefulSets with claim templates, headless Service, HPA and KEDA targets, a sidecar-mounted claim |
| `daemonset.yaml`                 | DaemonSets: a log agent with a `hostPath` and no Service, a node cache updated by surge   |
| `extra-services.yaml`            | HTTP by `httpRoute` and STUN by an extra LoadBalancer Service; a fixed name; a NodePort   |
| `raw-workload.yaml`              | Workload with raw image string                                                            |
| `name-collision.yaml`            | Name collision detection test                                                             |
| `bad-values/schema/*.yaml`       | Values the schema alone must reject: they render under `--skip-schema-validation`        |
| `bad-values/fail/*.yaml`         | Values a template `fail` must reject                                                      |
| `bad-values/skip-schema/*.yaml`  | Values the schema rejects and, under `--skip-schema-validation`, a backstop guard too     |
| `bad-values/skip-schema-render/*.yaml` | Nulls the schema rejects that render as their removal under `--skip-schema-validation` |
| `e2e/values.yaml`                | End-to-end install scenario for `make e2e` — see `tests/e2e/README.md`                    |

## Values reference

All configuration lives under `charts/global-chart/values.yaml`. See `charts/global-chart/README.md` for the auto-generated values table.

## Changelog

See [CHANGELOG.md](CHANGELOG.md) for version history, breaking changes, and migration guides. Upgrading from 2.x: follow *Migration guide from 2.x* in the 3.0.0 entry.

## Useful references

- Core values: `charts/global-chart/values.yaml`
- JSON Schema: `charts/global-chart/values.schema.json`
- Test scenarios: `tests/`
- Writing values for an application (the guide for values authors and their LLM): [`docs/values-authors/`](docs/values-authors/README.md)
- Make targets: `Makefile`
- GitHub workflow: `.github/workflows/helm-ci.yml`
- Domain terms: [`GLOSSARY.md`](GLOSSARY.md)
- Design decisions: [`docs/adr/`](docs/adr/)
- Contributing: [`CODING_STANDARDS.md`](CODING_STANDARDS.md) for templates and helpers, [`CLAUDE.md`](CLAUDE.md) for the commands and invariants
