# CLAUDE.md

Global-chart is a reusable Helm chart providing multi-workload Kubernetes
building blocks. `README.md` — feature list and examples. `CHANGELOG.md` —
version history and migration guides. `docs/adr/` — the decisions behind the
rules below.

## Commands

`make help` lists every target with what it runs and its parameters.
`make -s scenarios` prints the `TEST_CASES` values files, one per line, for
running a check script by hand.

Releases: chart-releaser publishes on every push to `main` whose `Chart.yaml`
`version` is not yet released (`skip_existing`). Every PR but a dependency bump
or a release leaves the version as is and adds its CHANGELOG entry under
`## [Unreleased]`, a test-only change included; a Breaking entry
(a new template `fail` is one, unless no values the last release accepted
reach it and the comment directly before it says why: `not Breaking:
<reason>`) also adds its bullet to the *Migration guide from <previous
release>* there, and `make lint-release` checks all three.
A Breaking entry, and a fixture's "it used to …" comment, state what the
last release did, not main: `make render VALUES=<fixture>
BASE=global-chart-<version> SKIP_SCHEMA=1`.
A change that alters what an earlier `[Unreleased]` entry states edits that
entry: the release ships one statement per behaviour. The bump is its own
release PR, made by `make release VERSION=x.y.z` (`tests/check-release.py`
says how it picks and refuses the version).

The Makefile's prerequisites define what each check runs; timing evidence lives
in README, *Testing & CI*. Rules about when to run what:

- Templates or values changed → `make lint-chart` and `make unit-test`;
  `valuesShape`, a type in `values.schema.json`, or a new map or list a
  template reads → also `make null-sweep`; a bound (`minimum`, `maximum`,
  `pattern`, `maxLength`), a new integer field, or a scenario value on a node
  `make scenario-coverage` counts as bounded → also `make bound-sweep`, whose
  `CANDIDATES` table takes every new `pattern` and `maxLength`.
- Schema or user-visible values changed (new fields, defaults, descriptions) →
  also `make generate-docs`, to refresh `charts/global-chart/README.md`.
- Runtime behaviour touched — `hook.yaml`, hook weights, delete policies,
  ServiceAccount lifecycle → `make e2e`. It is the only thing that sees the
  runtime half of the chart; `helm-unittest` only renders YAML. What it asserts
  and what in it is deliberate: `tests/e2e/README.md`.
- Any `kubectl` or `helm` call against a cluster → `--kubeconfig
  .bin/kind-kubeconfig`: the default context can be production, and the hook
  `.claude/hooks/kind-kubeconfig-only.py` blocks a call that does not name it.
  A cluster target starts a stopped kind cluster itself: run the target
  instead of probing the cluster with `kubectl`. How to probe the e2e cluster
  by hand: `tests/e2e/README.md`. After the tests that start the kind cluster,
  delete it with `make kind-delete`.

Offline renders: `.Capabilities.APIVersions` carries CRDs only during a real
install, so `helm template` of a KEDA or Gateway API scenario needs the
`--api-versions` in `HELM_API_VERSIONS` (`capabilities.apiVersions` in the
suites). `helm lint` evaluates no template `fail`: it logs it at INFO and
passes, so a `fail` is proven by `tests/bad-values/` and the suites;
`make lint-chart` turns any INFO fail but the CRD check into a FAIL.

## Architecture

### File Layout

- `charts/global-chart/templates/` — Helm templates; `_*.tpl` are the
  domain-split helpers below
- `charts/global-chart/values.schema.json` — JSON Schema
- `charts/global-chart/tests/` — helm-unittest suites, one `*_test.yaml` per
  template
- `tests/` — lint scenario values + `bad-values/` for rejection tests. Before
  adding a fixture, or a suite case for a value the schema rejects, read
  *Schema validation* in the README's *Testing & CI*: the subdirectory
  declares which mechanism must reject it
- `docs/values-authors/` — the guide for values authors and its examples,
  which are `TEST_CASES` scenarios: a change to a rule it states updates it

### Helper Files

**Every helper opens with a header comment carrying its own rules, its
rationale and its ADR link. Read that header before editing the domain** — it
is the source of truth, this table is only the routing.

| File | Domain |
|------|--------|
| `_helpers.tpl` | Naming and labels: `truncName`, `mergeLabels`, and every generated name with its truncation constant |
| `_image-helpers.tpl` | `imageString`, `imagePullPolicy`; mirrored by the image `pattern`s and `$defs/imageMap` in the schema (ADR 0018) |
| `_job-helpers.tpl` | The one pod spec of every hook and cronjob, both scopes: image resolution, CronJob and Job spec fields, `jobValuesPath` |
| `_serviceaccount-helpers.tpl` | Every ServiceAccount rendered or bound (`resolveServiceAccount`, the job resolver) and the SA side of the hook copies (ADR 0010, 0011) |
| `_hook-helpers.tpl` | The `helm.sh/hook*` annotations from the role table, the phase cut `hookReadsPrereqCopy`, the hook-copy consumer scans, `hookEntries` (the one walk over hooks) |
| `_render-helpers.tpl` | `workloadKind` / `isStatefulSet` / `isDaemonSet`, `replicaFloor`, `podVolumeNames`, `printScalar`, `isSet`, null checks (`rejectNull`, `rejectNullItems`, `isNamedEntry`, `isNonEmptyEntry`), a passthrough surface without its nulls (`passthroughYaml`, `dropNullsInPlace`, `isSetPassthrough`), render blocks, ports, `resolveBackend`, `podSpecOwners`, route lists |
| `_keda-helpers.tpl` | KEDA names, trigger and `authenticationRef` resolution |
| `_basicauth-helpers.tpl` | Envoy Basic Auth on an HTTPRoute: the `{SHA}` htpasswd hash; random credentials kept by Argo CD (ADR 0024) |
| `_jwt-helpers.tpl` | Envoy JWT authentication on an HTTPRoute: `jwtSpec`, the providers' render checks (issue #261) |
| `_validate-helpers.tpl` | Values paths, the `fail` shape, `validateValueTypes` / `valuesShape` (the kind of every map and list a template reads), cross-resource validators, `validateStatefulSets`, `validatePdbEvictions`, `validateNullItems` / `rejectNullInLists`, `hpaActiveTargets`, `requireCrd` / `requireGatewayApiCrd` |

### Invariants

Each line is the rule; the pointer is where its reasons and edge cases live.
Read the pointer before changing the domain it names.

1. **Workloads**: each `workloads.<name>` renders its own workload,
   Service, ServiceAccount, ConfigMap, Secret, HPA, PDB and NetworkPolicy,
   named `{release}-{chart}-{name}`. The workload is a Deployment, or by `kind`
   (ADR 0020) a StatefulSet, which adds a headless Service and its claim
   templates, or a DaemonSet, which takes no replica owner and no PDB.
   `extraServices.<key>` adds an *extra Service* each; `workloadServices`
   enumerates it with the workload's own. The selector label
   `app.kubernetes.io/component: {name}` keeps their pods apart, and a
   selector is immutable: README, *Decide before the first install*.
2. **Job scopes**: workload-scope hooks and cronjobs inherit from their
   workload, root-scope ones inherit nothing (*Root scope / workload
   scope* in `GLOSSARY.md`). `command` / `args` and `mountedConfigFiles` stay
   with the workload, and the `envFrom` lists add up. What is inherited, the
   opt-out toggles and the `envFrom` order: the *Inheritance* block of the
   `jobPodSpec` header in `_job-helpers.tpl`.
3. **Fallback chains**: job > workload > global, `hasKey` at every level; an
   explicit `[]` stops the fallback. `CODING_STANDARDS.md`.
4. **Hooks**: weights and delete policies come only from the role table in
   `_hook-helpers.tpl`, which keeps `prereq < SA < Job` and lets weights go
   negative. A hook reads *hook prerequisite copies* under their own names.
   Before touching `hook.yaml`, a weight, a delete policy or a copy, read the
   headers of `_hook-helpers.tpl` and `_serviceaccount-helpers.tpl`, then the
   ADR of the copy: 0011 (ServiceAccount), 0007 (ExternalSecret), 0010 (RBAC),
   0015 (cleanup on failure).
5. **Schema closure**: a `$defs` that declares its properties is closed
   (ADR 0006); a *passthrough surface* is closed when its shape is small and
   fixed, and otherwise declares only the fields a template reads (ADR 0017);
   the six `allOf` branches stay open. Every closure carries a fixture: read
   the docstring of `tests/bad-values/check-closure-coverage.py` before adding
   one. A *naming key* is constrained by `propertyNames`, or by a `$ref` on a
   list field (ADR 0008). `mountedConfigFiles` items carry no `required`: the
   templates check them, so `failedTemplate` tests stay possible. A *removed
   key* stays declared until the next major, so its `fail` is reached (ADR 0022).
6. **One replica owner**: `autoscaling` (HPA) and `keda` (ScaledObject)
   exclude each other per workload, and either one omits `spec.replicas`; a
   DaemonSet has no owner and takes neither
   (*Replica owner* in `GLOSSARY.md`, ADR 0003, ADR 0012). The owner and the
   fewest pods it keeps: `replicaFloor`.
7. **No `appVersion`**: `app.kubernetes.io/version` is emitted only when the
   consumer sets it through `global.commonLabels`; selectors never carry it.
8. **Ports**: the *primary port* has one source per side, `servicePrimaryPort`
   for the Service and `containerPorts` for the pod, and every consumer reads
   those helpers. Rules and the bugs behind them (issue #82): the headers in
   `_render-helpers.tpl`.
9. **Routing**: the *HTTP routing layer* is the Ingress, any number of
   HTTPRoutes, or both, shared hostnames included; *L4 routes* sit beside it.
   Rules: the headers of `l4routes.yaml` and `resolveBackend`.
10. **Scope**: the chart renders only what it can validate, with no free-form
    manifest field. ADR 0019.

### Resource Naming Limits

Kubernetes caps a name at 63 characters. The exceptions, and the helper owning
each: the header of `charts/global-chart/templates/_helpers.tpl`.

## Coding standards

`CODING_STANDARDS.md` — how templates and helpers are written: `default` on
booleans, `printScalar` for numbers, `hasKey` for inheritance, the
`<values path>: <problem>` shape of a `fail`, one home per enumeration. Read it
before writing a template or helper. The mechanical rules are checked by
`make lint-templates`, `make null-sweep-preflight` and `make null-sweep`.

## Agent skills

`GLOSSARY.md`, `docs/agents/` and `docs/adr/` are tracked. They stay out of the
chart package, which contains only `charts/global-chart/`.

### Delivery and orchestration

Before delegation, committing or reporting CI status, follow `docs/agents/delivery.md`.

### Issue tracker

GitHub Issues on `filippolmt/global-chart`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.
The repository is public: issues, PRs, commits, fixtures and examples use
generic names (`example-project`, `app`) and describe a downstream deployment
by its shape, never by its name.

### Triage labels

The five canonical triage roles, each label string equal to its role name. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.
