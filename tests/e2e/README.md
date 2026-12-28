# Runtime tests — `make e2e`

`helm-unittest` renders YAML; it cannot see the *runtime* half of this chart —
hook ordering, hook-weight sorting, `hook-delete-policy` cleanup, whether a
resource exists at the moment a hook Job schedules. Anything touching
`hook.yaml`, hook weights, delete policies or ServiceAccount lifecycle needs
`make e2e`.

## What the target does

`make e2e` downloads `kind` into `.bin/` (gitignored), creates a throwaway
cluster, installs KEDA (operator + CRDs, `kind-keda`) so the whole autoscaling
chain is exercised for real, installs External Secrets Operator with a
fake-provider `ClusterSecretStore` (`kind-eso`, `cluster-secret-store.yaml`),
installs `values.yaml` from this directory, then asserts: release deployed →
pre-install hook Job succeeded running as the chart-created SA's hook copy
`<sa>-hook` (ADR 0011), reading an
ExternalSecret's value through its hook copy by envFrom and by volume → the
copy and its Secret are gone after the hook phase → the surviving SA is the
real one, not the hook copy →
workload `command`/`args` rendered → the SA a root-level `cronJobs` entry
references exists in the cluster → every Service `targetPort` resolved to a
container port and got endpoints → a StatefulSet became ready behind its
headless Service, its claim is `Bound`, and a file written on it survived the
pod's replacement (issue #211) → a DaemonSet that tolerates every taint has
exactly one ready pod on every node (issue #215) → ScaledObject/TriggerAuthentication applied
with the `authenticationRef` resolved → KEDA marked the ScaledObject `Ready` and
created the derived HPA with the rendered bounds → the `cron` trigger actually
scaled the Deployment to its `desiredReplicas` → upgrade ran the pre-upgrade hook as `<sa>-hook` and kept the real SA's UID
(issue #141) → the pre-upgrade hook completed beside a native sidecar that
never exits, started before its main container (issue #262) →
upgrade did **not** reset `spec.replicas` on the KEDA-scaled Deployment → the
upgrade installs the same chart packaged under another version, so every
`helm.sh/chart` label moves: one in an immutable field (a selector,
`volumeClaimTemplates`) fails it →
rollback ran the pre-rollback hook as the `rbacs.roles` SA copy, reading the
ExternalSecret copy, the copies are gone and both real SAs kept their UID
(issue #143) →
post-delete hook read the ExternalSecret through its copy → uninstall leaves no orphaned
ConfigMap/Secret/ServiceAccount/ScaledObject/TriggerAuthentication/ExternalSecret, and the
derived HPA is garbage-collected with its ScaledObject → the StatefulSet's claim
survived the uninstall (ADR 0020).

Before all that, `check-helm-floor` runs `helm install --dry-run=client` through
`alpine/helm:3.18.5` and asserts that `NOTES.txt` warns about the Helm floor
(issue #116). It needs the cluster only because Helm 3 checks it is reachable
even on a client dry-run; nothing is applied. It reaches the API server on the
`kind` Docker network by the control-plane container's name, through its own
copy of the kubeconfig, so it never touches `~/.kube/config` either.

Also before it, `e2e-dryrun` (`e2e-routes` is its alias) installs the Gateway
API CRDs (standard channel, version pinned in the Makefile, no controller)
and only Envoy Gateway's SecurityPolicy CRD (`kind-envoy-gateway`,
`ENVOY_GATEWAY_VERSION` pinned in the Makefile) beside KEDA and ESO, and sends
every `TEST_CASES` scenario to the API server
as a server-side dry run. That runs the API server's whole validation, the
CRDs' own schemas and CEL rules included, which kubeconform, reading a
third-party copy of each schema field by field, does not: a RequestRedirect
rule carrying backendRefs passed every other check, and so would a
StatefulSet's `rollingUpdate` beside `OnDelete`. Nothing routes: an unattached
route is still a valid object. A scenario that renders nothing is skipped. A
new route kind goes in `GATEWAY_ROUTE_KINDS` too, which mirrors the kinds the
templates render.

`kind-envoy-gateway` applies the single upstream SecurityPolicy CRD
artifact at the pinned `envoyproxy/gateway` release tag (the Makefile carries
its URL), then waits for the CRD
to be established. Both `e2e-dryrun` and `bound-sweep` require it. The
`tests/httproute-basic-auth.yaml` and `tests/httproute-jwt.yaml` scenarios check the opt-in SecurityPolicy
against the API server's CRD validation; kubeconform uses the
[SecurityPolicy schema in the Datree CRDs catalog](https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/gateway.envoyproxy.io/securitypolicy_v1alpha1.json). Neither check tests authentication at runtime: no Envoy Gateway
controller or proxy is installed, and no authenticated request is sent.

Then `bound-sweep` sends the same scenarios again, each scalar with a bound set
in turn to a value the API server is likely to refuse (an int32 overflow, a
`"150%"`, a 253-character name). Each value the schema accepts must pass the
server-side dry run: a refusal means the schema is looser than the API server
there (issue #226). The rules and the candidate table:
`tests/bad-values/bound-sweep.py`.

Then `api-verdict` sends every `tests/bad-values/schema/` fixture, rendered
with `--skip-schema-validation`, to a server-side dry run with strict field
validation, and holds the verdict to the markers the fixture carries (issue
#287). The markers and their categories: `tests/bad-values/api-verdict.py`.

It also runs in CI as its own job in `.github/workflows/helm-ci.yml`.

Extend `values.yaml` and the assertion block in the `e2e` target when adding
runtime behaviour.

## `make e2e-argocd`

The same kind cluster, with Argo CD core (`kind-argocd`, version pinned in the
Makefile) and ESO instead of Helm running the hooks: under Argo CD `pre-install`
is `PreSync` and runs on every sync, and a failed operation marks every hook
`HookFailed`. `argocd/run.sh` packages the chart under a unique version, serves
it from an in-cluster Helm repository (`argocd/chart-repo.yaml`), applies
`argocd/application.yaml` and drives each sync itself (no automated sync), then
asserts: two syncs → the `pre-install` hook ran as `<sa>-hook`, the real SA kept
its UID, the copies are gone (issues #141, #149) → a PreSync hook that fails
after the copies (`argocd/break.yaml`) → the copies are gone at the failure
(`hook-failed`, ADR 0015) → with the failing hook fixed (`argocd/unbreak.yaml`)
the next sync passes (issue #164) → the Application is `Synced` with a
StatefulSet in it, and once its deletion cascades (the resources finalizer is
added first, so the StatefulSet itself goes) the StatefulSet's claim survives
(issue #211, ADR 0020). The race itself depends on the garbage
collector's timing and is not reproduced: what is asserted is that no copy
survives the failure for the next attempt to race against.

It is a script rather than a Makefile recipe because it waits on Argo CD
operations; the kubeconfig pinning is the Makefile's, as for `make e2e`.

## Deliberate, and easy to undo by accident

- Hook bodies **assert** their environment instead of echoing it — `echo` exits
  0 whatever the prereq copies contain, which would make the "hook Job
  succeeded" assertion vacuous.
- A sync that ends `Error` on a **`ComparisonError` runs once more**: the
  repo-server never rendered the manifests (a timeout or a DNS miss inside
  kind), so nothing of the chart was judged. A sync the chart breaks ends
  `Failed` and is never retried, or the failing-hook step would pass.
- The Argo CD claim check first waits for the **StatefulSet to be deleted**.
  Without the resources finalizer, deleting the Application deletes nothing,
  and the claim survives for the wrong reason.
- The endpoint assertions read the **EndpointSlice ports**, not just whether the
  Service exists. A Service whose `targetPort` names nothing is created happily
  and its pod reports `serving: true`; only `ports: null` on the slice reveals
  it. Asserting on the Service object alone would be vacuous in the same way.
- One `pre-install` hook carries a **negative** `weight`, which drives the
  derived prereq weights negative too. That is the only runtime coverage of the
  never-floor-at-0 rule: with a floor, the prereq ConfigMap sorts after the Job
  and the Job starts without it. Keep a negative-weight hook in the scenario.
- The `cron` trigger is deliberate: no network, no external metric source. Its
  window covers the whole day bar one minute, so a run started in that blind
  minute before midnight UTC will fail the scale assertion.

## Noise that is not a bug

Installing KEDA logs `Warning: unrecognized format "int32"` (and `int64`). It
comes from KEDA's own CRDs — the ScaledJob schema embeds `batch/v1` JobSpec,
which carries many such formats — and Kubernetes warns on any format outside its
closed list while validating on `type: integer` regardless. Not worth filtering:
suppressing it means swallowing the install's stderr, which would hide real
server warnings too.

## Never a hand-rolled `helm install`

**Never run `helm install` against whatever `kubectl` context happens to be
selected** — it can be production. `make e2e` pins `KUBECONFIG` to
`.bin/kind-kubeconfig` and can only ever reach its own kind cluster; keep it
that way. A one-off probe of the e2e cluster (a `kubectl` server-side dry run,
a `helm get`) names it the same way, never through the default context:
`kubectl --kubeconfig .bin/kind-kubeconfig --context kind-global-chart-e2e …`.
A new worktree has no `.bin/kind-kubeconfig` (`.bin/` is gitignored and not
copied): any cluster target, `make kind-cluster` for one, writes it and reuses
the one kind cluster every worktree shares; a probe before that fails on
`stat .bin/kind-kubeconfig`.
The project hook `.claude/hooks/kind-kubeconfig-only.py` blocks an agent's
`kubectl` or cluster `helm` call that does not name that kubeconfig (a dry run
went to the default context in the #254 session). The target also repoints the API server at the control-plane
container's address when it runs inside a container, where the kubeconfig's
`127.0.0.1` is the Docker host rather than the caller.

## When it fails

A failed `make e2e` prints the namespace's Jobs and pods, its last events and
the logs of every Job pod that did not succeed, then removes the namespace: a
hook timeout reports only "Job in progress", and these name the cause (issue
#262). `make e2e E2E_KEEP=1` leaves the namespace in place for a probe by hand;
the next run clears it.
