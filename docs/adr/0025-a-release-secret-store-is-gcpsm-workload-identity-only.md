---
status: accepted
---

# A release secret store is a GCP Secret Manager store on Workload Identity, copied for the hook phase

`externalSecrets` renders ExternalSecrets that name a store, but the chart could
not render the store (issue #359). A tenant on a per-namespace `SecretStore`
backed by GCP Secret Manager through direct Workload Identity Federation (a KSA
with no `iam.gke.io/gcp-service-account` annotation, IAM bound to
`…/subject/ns/<ns>/sa/<ksa>`) kept a second Application just for the store and
its ServiceAccount. In an Argo CD AppProject that admits the chart only, that
Application has to live in another project.

## The decision

- **A root map `secretStores`, sibling of `externalSecrets`.** Each entry renders
  a *release secret store* (see `GLOSSARY.md`): a namespaced `SecretStore` in the
  release namespace. `ClusterSecretStore` is out: a release would create an
  object every namespace shares, and its uninstall would break them all. The
  entry has no `kind`: it has one value.
- **The store is named after its key, verbatim.** An ExternalSecret names it as
  it names any store, `secretstore: { kind: SecretStore, name: <key> }`, and the
  chart recognises one of its own stores by that pair. The match is exact, not a
  heuristic: two SecretStores in one namespace cannot share a name. Two releases
  in one namespace with the same key collide, as they already do on an explicit
  `target.name` or `serviceAccount.name`. A reference with `kind` unset counts
  as `SecretStore`, ESO's default.
- **One provider, `gcpsm`, closed in full, with `workloadIdentity` its only
  auth.** ADR 0019: the chart renders what it can validate. ESO's
  `spec.provider` holds 43 providers, a large and growing surface that ADR 0017
  would leave open. Admitting one provider and closing it keeps every rendered
  field checked. Within `gcpsm` the fields around auth (`projectID`, `location`,
  `secretVersionSelectionPolicy`, and `clusterLocation`, `clusterName`,
  `clusterProjectID` under `workloadIdentity`) have been stable; what ESO added
  in the last two years were auth methods (`workloadIdentityFederation`,
  `gcpServiceAccountEmail`). Admitting one auth method makes the shape small
  and fixed in the sense of ADR 0017. Another provider or auth method is its
  own issue, with its own closure. The store is gated by `requireCrd`, as KEDA
  and Gateway API resources are; ExternalSecrets are not. An offline
  `helm template` with `secretStores` therefore needs
  `--api-versions external-secrets.io/v1/SecretStore`.
- **The store's ServiceAccount is declared on the entry, by name.**
  `serviceAccount.name` is required: the IAM binding is keyed on it, so the
  chart never generates it. `create` defaults to true; `false` binds a
  ServiceAccount the entry does not create. The chart writes
  `workloadIdentity.serviceAccountRef.name` from it, and the schema rejects
  `serviceAccountRef` under `provider`: one name, one place. A created
  ServiceAccount carries the chart's labels and no workload's.
  `$defs/secretStore.serviceAccount` does not reuse `$defs/serviceAccount`:
  there `name` is optional and `automount` is declared, while here the name is
  required and no pod runs as the ServiceAccount; reusing it would open the
  closure to fields the entry has no use for (ADR 0006).
- **Hook prerequisite copies, under their own names** (ADR 0007, 0011). When a
  hook prerequisite copy of an ExternalSecret reads a release secret store, the
  chart emits a copy of the store, `<store>-hook`, which the ExternalSecret copy
  names. When the store's ServiceAccount is release-created, the store copy
  authenticates as its copy, `<sa>-hook`, whichever entry creates it; when it
  is external, as the original. A store no copy-reading hook reaches gets no copy.
  The ExternalSecret copy naming the store copy is a third difference from
  the original, beside the two ADR 0007 lists; it is the one the RoleBinding
  copy already makes when it binds the ServiceAccount copy (ADR 0010).
- **A role table row for the store, Job − 8.** At one weight Argo CD orders by
  kind, and `ExternalSecret` sorts before `SecretStore`: the ExternalSecret copy
  would reconcile against a store that does not exist yet. Under Argo CD, a
  non-Job hook resource that goes `Degraded` fails the sync (ADR 0007,
  *Consequences*). The store copy and its ServiceAccount copy take a new row at
  Job − 8; within it Argo CD applies `ServiceAccount` before custom kinds, while
  Helm orders one weight by `metadata.name`. That alphabetical order is
  harmless: Helm waits on neither, and ESO retries the store until its
  ServiceAccount exists. The ordering invariant becomes
  `store (w-8) < prereq (w-7) < SA (w-5) < Job (w)`.

## Considered options

- **`provider` as a passthrough surface, open** (the issue's proposal).
  Rejected: the largest open surface in the chart, where a misspelt auth field is
  pruned by the CRD and the sync stays green.
- **Store and ServiceAccount as hooks under their real names** (the issue's
  proposal for the ordering). Rejected: a copy never carries the real resource's
  name (`GLOSSARY.md`, *Hook prerequisite copy*). Hook resources are outside the
  release, so `helm uninstall` leaves them in the namespace, and Argo CD
  recreates them on every sync.
- **No copies: a copy-reading hook that reads a release secret store is a render
  `fail`.** Rejected: it rules out the `pre-install` migration that reads its
  credentials from that store, the case copies exist for.
- **The store named `<fullname>-<key>`, referenced through a new field.**
  Rejected: a new way to name a store, for a collision the chart already accepts
  on explicit names.

## Consequences

- **A second IAM binding.** With a release-created ServiceAccount, the hook phase
  authenticates as `<sa>-hook`, so the GCP principal for that name needs the same
  Secret Manager role as `<sa>`. ADR 0011 states the same price for workload
  ServiceAccounts. `create: false` on a ServiceAccount the release does not
  create avoids it: the store copy uses the external ServiceAccount as is. A
  `create: false` naming a ServiceAccount the release creates elsewhere (a
  workload's) still gets its copy, and still needs the binding.
- **No live end-to-end test.** The store authenticates only on GKE. The render
  suites, the schema fixtures and a server-side dry run against ESO's CRD check
  it; `make e2e` keeps ESO's fake provider.
- **Facts this ADR rests on**, verified on 2026-12-19 at ESO v3.0.0:
  `apis/externalsecrets/v1/secretstore_gcpsm_types.go` (the `gcpsm` shape and its
  history), `secretstore_types.go` (one provider, `MinProperties`/`MaxProperties`
  1), `providers/v1/gcp/secretmanager/workload_identity.go` (no annotation: the
  identity-binding token is used directly; cluster fields fall back to the
  metadata server); Helm v3.22.2 / v4.3.3 `pkg/action/uninstall.go` (hooks are
  not deleted at uninstall), `pkg/action/hooks.go` (`hookByWeight.Less`: equal
  weights order by `metadata.name`). The render test proves only that the store
  copy's weight is below the ExternalSecret copy's.
