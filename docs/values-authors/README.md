# Writing values for global-chart

For the *values author* (`GLOSSARY.md`) and the LLM that helps them: the
rules that are easy to get wrong, and one complete example per common task.
This file is versioned with the chart: read it at the tag of the chart version
your application pins (`global-chart-<version>`).

## What the chart is for

One release runs one application: any number of `workloads.<name>` entries
(each a Deployment, or by `kind` a StatefulSet or a DaemonSet), each with its
own Service, ServiceAccount, ConfigMap, Secret, NetworkPolicy and, except on a
DaemonSet, HPA and PDB, named `<fullname>-<name>` (`<release>-global-chart`
unless the release name already contains `global-chart`, or `nameOverride` /
`fullnameOverride` say otherwise). Around them: CronJobs and Helm hook
Jobs, ExternalSecrets, an Ingress, Gateway API routes or both, RBAC, KEDA.

Every field is in `charts/global-chart/values.schema.json`, with its
`description`. The chart's own objects are closed: a key the schema does not
declare is rejected. The blocks whose shape belongs to Kubernetes (`affinity`,
`securityContext`, probes, `resources`…) are handed on as written: the API
server, not the chart, checks them.

## Examples

Each one is a complete values file that `make lint-chart` renders in CI.

| Task | File |
|------|------|
| Web application behind an Ingress, with an HPA and a PDB | [`examples/web.yaml`](examples/web.yaml) |
| Queue worker: same image, another command, no Service | [`examples/worker.yaml`](examples/worker.yaml) |
| Scheduled job, in a workload and at the root | [`examples/cronjob.yaml`](examples/cronjob.yaml) |
| Database migration before the new pods | [`examples/migration-hook.yaml`](examples/migration-hook.yaml) |
| Secret from an external store, read by a workload and its hook | [`examples/externalsecret.yaml`](examples/externalsecret.yaml) |
| HTTP through the Gateway, a UDP port (STUN) straight to the pod | [`examples/direct-udp.yaml`](examples/direct-udp.yaml) |

## Rules that are easy to get wrong

**The selector is immutable.** A workload's selector is built from
`app.kubernetes.io/name` (the chart name, or `nameOverride`),
`app.kubernetes.io/instance` (the release name) and
`app.kubernetes.io/component` (the key under `workloads`). Decide them
before the first install. Renaming a `workloads` key renames the workload
too: the old one is deleted, a new one created. `nameOverride` set later
renames it the same way, unless `fullnameOverride` keeps the name: then only
the label changes, and the upgrade fails with `field is immutable`. Changing
`kind` (Deployment, StatefulSet, DaemonSet) replaces the workload as well.

**`kind: DaemonSet` is for a pod per node**: a log collector, a metrics agent,
a node cache. A service that needs several replicas is a Deployment, even when
they should sit on different nodes.

- The eligible nodes are chosen by `affinity.nodeAffinity` (or `nodeSelector`),
  and `tolerations` admit the tainted ones. The pod count follows them:
  `replicaCount`, `autoscaling`, `keda`, `pdb` and `topologySpreadConstraints`
  are rejected.
- Its Service, on by default, reaches a pod on any node, not the one on the
  caller's node. An agent that serves no port sets `service.enabled: false`.
- `updateStrategy.rollingUpdate` takes exactly one non-zero value between
  `maxUnavailable` (default 1) and `maxSurge` (default 0): `maxSurge` needs
  `maxUnavailable: 0` beside it.
- Host network and host PID (`hostNetwork`, `hostPID`) are not available, nor
  is `hostPort`: an agent that needs them, as node exporters usually do, does
  not fit the chart.

**Where a job lives decides what it inherits.** A hook or cronjob declared
under `workloads.<name>.hooks` / `.cronJobs` (*workload scope*) inherits from
that workload: `image`, `configMap`, `secret`, `serviceAccount`,
`envFromConfigMaps` / `envFromSecrets`, `externalSecrets`,
`additionalEnvs`, `imagePullSecrets`, `hostAliases`,
`podSecurityContext`, `securityContext`, `automountServiceAccountToken`,
`nodeSelector`, `tolerations`, `affinity`, `priorityClassName`, and
`dnsConfig` for a cronjob only. An
explicit value overrides; an empty `{}` or `[]` stops the inheritance, and so
does `priorityClassName: ""`.
The list fields below are the exceptions.

- Never inherited: `command`, `args`, `mountedConfigFiles`, `resources`,
  probes, `volumes`, `volumeMounts`, `extraInitContainers`. A job without
  `command` runs the image's entrypoint. A job without `resources` gets the
  chart's `defaults.resources`, not the workload's. A job mounts its own
  `volumes`, plus the inherited `externalSecrets` entries that carry a
  `mountPath`.
- `additionalEnvs` cannot be stopped: the job's own `env` is appended to the
  workload's.
- `envFromConfigMaps` / `envFromSecrets` add up: the job's own come after the
  workload's. To drop what it inherits, set `false` on
  `inheritWorkloadConfigMap`, `inheritWorkloadSecret`,
  `inheritWorkloadEnvFromConfigMaps` or `inheritWorkloadEnvFromSecrets`.
  A job's own `externalSecrets` replaces the inherited list instead.
- `priorityClassName` is inherited: a cronjob of a workload with a preempting
  class preempts on every run. `priorityClassName: ""` on the job stops it.
- A job under the root `hooks` / `cronJobs` (*root scope*) inherits nothing.
  It sets `image`, or `fromWorkload: <name>`, which copies only the image and
  its `pullPolicy`. Without a `serviceAccount` or `serviceAccountName`, it gets
  a ServiceAccount of its own.

**A migration is a hook of the workload it migrates**, `pre-install` and
`pre-upgrade` under `workloads.<name>.hooks`, not a root hook: it then runs the
image being rolled out, with the workload's configuration, before the new
pods. Normal resources are created after the `pre-*` hooks, so the chart gives
such a hook copies of what it needs (its workload's ConfigMap and Secret, a
ServiceAccount the release creates, an ExternalSecret it references) under
their own names. An identity bound to the ServiceAccount's name (GCP Workload
Identity, AWS IRSA) does not reach the copy: bind a ServiceAccount created
outside the release instead.

**Reference an ExternalSecret by its `externalSecrets` key**, in the
workload's or the job's `externalSecrets` list, never by the Secret name it
produces in `envFromSecrets`. Only a reference by key gives a `pre-*` hook a
copy that exists before the hook runs; by name, the hook waits for a Secret
nothing has created yet on the first install.

**A store the release owns is a `secretStores` entry**, a *release secret
store*: a `SecretStore` named after its key, verbatim, on GCP Secret Manager
with Workload Identity, the only provider and auth method the chart renders.
An ExternalSecret reads it as any store, `secretstore: { kind: SecretStore,
name: <key> }`. `serviceAccount.name` is required and used as written, since
the IAM binding on `…/sa/<name>` is keyed on it; the chart creates that
ServiceAccount unless `create: false`, and writes the store's
`serviceAccountRef` itself, so `provider` never names one.

A hook that reads an ExternalSecret copy in a `pre-*` or `post-delete` phase
reads the store through a copy too, `<store>-hook`: the store itself is a
normal resource, absent then. With a release-created ServiceAccount that copy
authenticates as `<sa>-hook`, so the GCP principal `…/sa/<sa>-hook` needs the
same Secret Manager role as `…/sa/<sa>`. With `create: false` naming a
ServiceAccount the release does not create, it authenticates as that one, as
is, and one binding serves both phases. A `create: false` naming one the
release creates elsewhere, such as a workload's, still gets `<sa>-hook`.

**A helper that runs for the whole job is a native sidecar**: an entry of the
job's own `initContainers` with `restartPolicy: Always`, such as a database
proxy next to a migration. The Job completes when the main container exits,
once the sidecar stops on SIGTERM: one that ignores it holds the Job for its
`terminationGracePeriodSeconds`, 30 seconds by default.
It needs Kubernetes 1.29 or later: on an older cluster the entry runs as a
plain init container that never exits, and the hook hangs until its
`activeDeadlineSeconds` or the Helm or Argo CD timeout. An init container is
rendered as written: in a *copy-reading hook* (`GLOSSARY.md`: a `pre-*` other
than `pre-delete`, or `post-delete`), one that names a release Secret reads
that Secret, not its copy, and waits for it on the first install.

**`envFrom` order: the last source wins on a shared key.** A workload lists
`configMap`, `envFromConfigMaps`, `secret`, `envFromSecrets`, then
`externalSecrets`: a Secret always beats a ConfigMap. A workload-scope job
lists what it inherits (the workload's `configMap`, `secret`,
`envFromConfigMaps`, `envFromSecrets`, `externalSecrets`), then its own
(`envFromConfigMaps`, `envFromSecrets`, `externalSecrets`): its own beat the
workload's. A variable in `env` / `additionalEnvs` beats every `envFrom`
source. See *Environment source* in `GLOSSARY.md`.

**One replica owner.** `autoscaling.enabled` (HPA) or `keda.enabled`, never
both. Either one owns the count, and the workload renders no `spec.replicas`.
Without an autoscaler, `replicaCount` defaults to 2. A DaemonSet takes none of
the three.

**A policy on more than one workload is a `networkPolicies` entry.**
`workloads.<name>.networkPolicy` selects that workload's pods alone. A default
deny, or a policy on several workloads or on job pods, is an entry of the root
map `networkPolicies`, with `podSelector` and `policyTypes` both required and no
`enabled` flag. `podSelector: {}` also selects the pods of the namespace the
release does not own. `policyTypes`, on a workload's `networkPolicy` too when
set, lists every direction that has rules, or the render fails; a direction
listed with no rules is denied. Three things break under a default deny:

- a `pre-upgrade` hook runs under the policies of the previous release, so with
  egress denied it needs an allow rule released before it. A `pre-install` hook
  runs before the release's policies exist;
- the `helm test` connection pod, when ingress is denied and no policy allows it;
- DNS, when egress is denied: allow port 53, UDP and TCP.

**A UDP port goes through `udpRoutes` or an extra Service, depending on who
must see the client.** Gateway API does not say whether a UDPRoute backend sees
the client's address: it is up to the controller. Use `udpRoutes`, on a
`service.extraPorts` entry, when the protocol does not care, or when your
controller keeps both the client's IP and its port. Use
`extraServices.<key>` with `type: LoadBalancer` when the protocol needs them
and the controller proxies UDP, as Envoy Gateway does: STUN answers with the
address it sees, and behind a proxy that is the proxy's. Keep HTTP on the
primary ClusterIP Service: `service.type: LoadBalancer` would make every port
of the workload public, HTTP included.

Such a Service sets `externalTrafficPolicy: Local`. With `Cluster`, the
Kubernetes default, any node may forward the packet to a pod elsewhere, and the
pod sees that node's address and another port. With `Local` a node without a
ready pod drops the traffic, so the load balancer must health-check the nodes.
`loadBalancerIP` is deprecated by Kubernetes since 1.24 and depends on the
provider: check whether yours wants an annotation instead.

**An extra Service is named `<workload fullname>-<key>`, or by its `name`.**
Set `name` only for a client that needs an exact host: it is used verbatim, so
two releases in one namespace cannot both use it, and the chart cannot see a
clash with a Service outside the release. An extra Service renders with
`service.enabled: false` too, and is never the backend of an Ingress or a route.

**No free-form manifest field.** There is no `extraObjects`, `rawResources`
or similar, and none will be added ([ADR 0019](../adr/0019-the-chart-renders-only-what-it-can-validate.md)).
An object the chart cannot render belongs in another chart or in the
application's own manifests. Do not move a rejected block somewhere else that
accepts it, and keep `--skip-schema-validation` out of the application's CI.

**Envoy Basic Auth is per HTTPRoute, with credentials preserved by Argo CD.**
`httpRoute.basicAuth` defaults to `{enabled: false, username: admin}`; each
`httpRoutes.<key>` accepts the same optional block. Enabling it creates a
SecurityPolicy named exactly like the route, targeting only that HTTPRoute,
and an Opaque Secret named `<routeName>-basic-auth`, never truncated.
Before the first sync, the Application must set `ignoreDifferences` for that
exact Secret's group (`''`), kind, name and namespace with `jsonPointers: [/data]`,
**and** `syncPolicy.syncOptions: [RespectIgnoreDifferences=true]`. Preserve the
whole `username`, `password`, `.htpasswd` tuple: the password is random on every
render, and later username edits in values are ignored along with all `/data`
drift. No Job, ExternalSecret or `lookup` retains it; direct Helm upgrades
rotate it, and stable credentials without this Argo CD configuration are
unsupported. Deletion/pruning/recreation rotates too; plan an outage to recreate
and regenerate the whole tuple atomically, not a force/replace sync or edits to
individual keys. There is no password value to set.

The platform must supply HTTPS; selecting a listener does not guarantee TLS or
that the listener exists. Every path, including health endpoints, is protected
on this route only. Other routes, even overlapping hostname/path routes to the
same backend, can bypass it. The password is plaintext-readable in the Secret
and render/repo-server caches; base64 is not encryption. See the
[root README's dev example and Application settings](../../README.md#protecting-an-httproute-with-envoy-basic-auth)
before enabling it.

**Envoy JWT authentication is per HTTPRoute too.** `httpRoute.jwt` (and the
same block on each `httpRoutes.<key>`) renders a SecurityPolicy named like the
route, targeting it, with `providers` as Envoy Gateway's
`spec.jwt.providers`; no Secret, and never beside `basicAuth` on the same
route. What a provider needs and what fails the render: the
[root README](../../README.md#protecting-an-httproute-with-envoy-jwt-authentication).

**Offline renders of a CRD.** KEDA and Gateway API routes are checked against
the cluster's API versions: `helm template` needs `--api-versions
keda.sh/v1alpha1`, `--api-versions gateway.networking.k8s.io/v1/HTTPRoute`
(or `TCPRoute`, `UDPRoute`). Envoy Basic Auth and JWT also need `--api-versions
gateway.envoyproxy.io/v1alpha1/SecurityPolicy`, a release secret store
`--api-versions external-secrets.io/v1/SecretStore`. The fail message names the
flag. ExternalSecrets need none.

## Reading a failure

A render the chart refuses fails in one of two ways.

The schema, for a key or a type it does not accept. The path is a JSON
pointer:

```
Error: values don't meet the specifications of the schema(s) in the following chart(s):
global-chart:
- at '/workloads/web': additional properties 'replicas' not allowed
```

A template `fail`, for a rule between values. The message leads with the
values path of the key holding the wrong value, then the problem:
`<values path>: <problem>`.

```
Error: execution error at (global-chart/templates/cronjob.yaml:19:17): cronJobs.report.fromWorkload: references workload 'api', which does not exist in .Values.workloads
```

When a rule ties two keys, the message names both:

```
Error: execution error at (global-chart/templates/pdb.yaml:30:6): workloads.web.pdb.minAvailable: 1 allows no voluntary eviction with workloads.web.replicaCount: 1, so kubectl drain and cluster-autoscaler scale-down never finish on its node. Lower it, or set maxUnavailable: 0 instead to block evictions on purpose.
```

Fix the key the path names; the template file and line are the chart's, not
yours. A key removed in a major release fails the same way, naming its
replacement. The *Migration guide* sections of `CHANGELOG.md` cover each
major.

## Pointing an application repository at this guide

Put this in the application's AGENTS.md (or CLAUDE.md), with the chart
version the application pins:

```markdown
## Helm values

The values files in this repository configure global-chart <version>
(https://github.com/filippolmt/global-chart). Before editing them, read the
guide for that version:
https://github.com/filippolmt/global-chart/blob/global-chart-<version>/docs/values-authors/README.md
Every field and its description: charts/global-chart/values.schema.json at the
same tag. Do not work around a schema error or a render fail by moving values
to another field: fix the values path the error names. When you bump the chart
version, update the version in both links.
```
