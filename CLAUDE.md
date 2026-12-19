# CLAUDE.md

Global-chart is a reusable Helm chart providing multi-workload Kubernetes
building blocks. `README.md` — feature list and examples. `CHANGELOG.md` —
version history and migration guides. `docs/adr/` — the decisions behind the
rules below.

## Commands

```bash
make all                    # check + null-sweep + generate + kubeconform + kube-linter
make check                  # the fast loop; its prerequisites in the Makefile are what it runs (not null-sweep: make all and CI run it)
make lint-chart             # lint every scenario in TEST_CASES
make lint-templates         # the mechanical rules of CODING_STANDARDS.md
make lint-docs              # every file a document or a comment points at exists
make lint-shell             # a value piped onward goes through printf, not echo
make lint-glossary          # no phrase GLOSSARY.md avoids with one reading only (`tests/lint-glossary.py` lists them)
make lint-inheritance       # the schema and docs/values-authors/ state what a job inherits as the jobPodSpec header lists it
make unit-test              # helm-unittest suites via Docker, then check-basic-auth.py (local helm); SUITE=tests/hpa_test.yaml runs one suite
make lint-labels            # the triage labels of docs/agents/triage-labels.md exist on GitHub (needs gh)
make scenario-coverage      # every map or list node of the schema set by a scenario, every type a node accepts used by one
make schema-descriptions    # every schema property carries a description
make schema-bounds          # every schema integer has a maximum within 2^53-1, every digit string a digit count
make lint-release           # Chart.yaml's version is the CHANGELOG's last release, or the one its top section names; a change to charts/ or tests/ since RELEASE_BASE (origin/main) has its entry
make release VERSION=4.1.0  # the release PR's edit: [Unreleased] renamed, Chart.yaml bumped, README regenerated
make null-sweep-preflight   # schema/valuesShape, nullItemFields and scenario pod-spec-owner contracts; no mutation renders
make null-sweep             # preflight, then null every values node and give each map/list the wrong type: render or fail naming its path
make generate-docs          # regenerate the helm-docs README
make e2e                    # install/upgrade/rollback/uninstall on a throwaway kind cluster (runs e2e-dryrun first)
make e2e-dryrun             # every TEST_CASES scenario, server-side dry run against the real API server and CRDs
make bound-sweep            # every bound value the schema accepts on a scenario node, server-side dry run (runs before make e2e)
make api-verdict            # every schema/ fixture's API server verdict as its # API accepts / # API rejects markers state (runs before make e2e)
make e2e-argocd             # the same cluster, synced by Argo CD (hook lifecycle under Argo)
make render VALUES=tests/test01/values.01.yaml TEMPLATE=workload.yaml  # TEMPLATE left out: the whole chart; SKIP_SCHEMA=1: --skip-schema-validation; BASE=main: diff against that ref, errors included
make render-diff BASE=main  # every scenario renders the same manifests as BASE: the proof a rename or refactor changes none; QUOTES=ignore when it only quotes
make mutate FILE=<path> FROM='<text>' TO='<text>' CHECK=<target>  # the proof a check goes red: CHECK green on FILE, red on FROM→TO; FROM must occur exactly once; FILE restored
make -s scenarios           # the TEST_CASES values files, one per line, for running a check script by hand
```

Releases: chart-releaser publishes on every push to `main` whose `Chart.yaml`
`version` is not yet released (`skip_existing`). Every PR but a dependency bump
or a release leaves the version as is and adds its CHANGELOG entry under
`## [Unreleased]`, a test-only change included; a Breaking entry
(a new template `fail` is one) also adds its bullet to the *Migration guide
from <previous release>* there, and `make lint-release` checks all three.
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
  by hand: `tests/e2e/README.md`.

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
| `_render-helpers.tpl` | `workloadKind` / `isStatefulSet`, `replicaFloor`, `podVolumeNames`, `printScalar`, `isSet`, null checks (`rejectNull`, `rejectNullItems`, `isNamedEntry`, `isNonEmptyEntry`), a passthrough surface without its nulls (`passthroughYaml`, `dropNullsInPlace`, `isSetPassthrough`), render blocks, ports, `resolveBackend`, `podSpecOwners`, route lists |
| `_keda-helpers.tpl` | KEDA names, trigger and `authenticationRef` resolution |
| `_basicauth-helpers.tpl` | Envoy Basic Auth on an HTTPRoute: the `{SHA}` htpasswd hash; random credentials kept by Argo CD (ADR 0024) |
| `_jwt-helpers.tpl` | Envoy JWT authentication on an HTTPRoute: `jwtSpec`, the providers' render checks (issue #261) |
| `_validate-helpers.tpl` | Values paths, the `fail` shape, `validateValueTypes` / `valuesShape` (the kind of every map and list a template reads), cross-resource validators, `validateStatefulSets`, `validatePdbEvictions`, `validateNullItems` / `rejectNullInLists`, `hpaActiveTargets`, `requireCrd` / `requireGatewayApiCrd` |

### Invariants

Each line is the rule; the pointer is where its reasons and edge cases live.
Read the pointer before changing the domain it names.

1. **Workloads**: each `workloads.<name>` renders its own workload,
   Service, ServiceAccount, ConfigMap, Secret, HPA, PDB and NetworkPolicy,
   named `{release}-{chart}-{name}`. The workload is a Deployment, or a
   StatefulSet with `kind: StatefulSet` (ADR 0020), which adds a headless
   Service and its claim templates. The selector label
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
   exclude each other per workload, and either one omits `spec.replicas`
   (*Replica owner* in `GLOSSARY.md`, ADR 0003, ADR 0012). The owner and the
   fewest pods it keeps: `replicaFloor`.
7. **No `appVersion`**: `app.kubernetes.io/version` is emitted only when the
   consumer sets it through `global.commonLabels`; selectors never carry it.
8. **Ports**: the *primary port* has one source per side, `servicePrimaryPort`
   for the Service and `containerPorts` for the pod, and every consumer reads
   those helpers. Rules and the bugs behind them (issue #82): the headers in
   `_render-helpers.tpl`.
9. **Routing**: one *HTTP routing layer* (Ingress or HTTPRoutes), any number
   of *L4 routes*. Rules: the headers of `l4routes.yaml` and `resolveBackend`.
10. **Scope**: the chart renders only what it can validate, with no free-form
    manifest field. ADR 0019.

### Resource Naming Limits

Kubernetes caps a name at 63 characters, so most resources truncate there. Eight
exceptions, each owned by a name helper in `_helpers.tpl` (the StatefulSet's by
`validateStatefulSets`, the two key-named ones by `values.schema.json`):

| Resource | Limit |
|----------|-------|
| CronJobs | 52 — Kubernetes appends an 11-char timestamp to the Job it creates |
| StatefulSets | 52, a render `fail` in `validateStatefulSets`, not a truncation: each pod's `controller-revision-hash` label is `<name>-<hash>`, the hash up to 10 chars. Truncating would split the StatefulSet's name from its Service and HPA |
| `mountedConfigFiles` `name` | 52, DNS-1123 label, enforced by `values.schema.json` — it feeds the pod volume name, and a volume name is a DNS-1123 *label* |
| Mounted config file ConfigMap | Not truncated at all: a ConfigMap name is a DNS *subdomain*, so it has room the volume does not. Truncating would manufacture the collision `validateNameCollisions` exists to catch |
| Basic Auth Secret | Not truncated, for the same reason: `<route name>-basic-auth`, a DNS subdomain, on a route name of at most 63 |
| Release secret store | 253: its `secretStores` key, verbatim, a DNS subdomain enforced by `values.schema.json` (ADR 0025) |
| Store copy (`secretStoreHookName`) | 253: `<key>-hook`, truncated as a DNS subdomain; a key at the limit truncates back onto the store, which `validateNameCollisions` catches |
| Role copy (`rbacRoleHookName`) | 253: `<role name>-hook`, truncated as a DNS subdomain, for the same reason |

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
