# Coding standards

How templates and helpers are written in this chart. Read before writing a
template or helper, and in review, where these rules are enforced.

Two kinds of rule:

- **Mechanical**: a fixed pattern, so a check enforces it and the review need
  not. `make lint-templates` (`tests/lint-templates.py`, its docstring lists
  them): `default true` on a boolean, `set` on `.Values`, the shape of a
  `fail` message, a suite per template, a quoted name, the release namespace
  on every object, a ServiceAccount rendered only by `renderServiceAccount`.
  `make null-sweep` nulls
  every values node of every scenario, then gives each map and list the wrong
  type, after its contract preflight. `make null-sweep-preflight` runs only
  those contracts: `valuesShape` against the schema's types, `nullItemFields`
  against `valuesShape`, and scenario pod-spec owners against `valuesShape`.
  It does not test mutation renders. `make e2e-dryrun` sends
  every scenario to a real API server. `lint-templates`' kind-fields rule
  holds the backstop guard's `$kindOnly` to the schema's `if/then/else` on
  `kind`, and its workload-kind rule keeps a quoted kind (`"Deployment"`) in
  `workloadKind`, `isStatefulSet`, `isDaemonSet` and `$kindOnly`. `make lint-glossary` keeps
  out the phrases GLOSSARY.md avoids with one reading only. The rules stay
  written below for their reason; the check is what holds them.
- **Judgement**: no pattern can see it — the review's job.

## Template rules

Hard-won. Violating them causes subtle bugs.

**Boolean/numeric fields — never use `default`:**
```yaml
# WRONG: default true $var replaces false with true
enabled: {{ default true $deploy.enabled }}
# CORRECT: isSet is "present and not null" — a null is unset, the default applies
enabled: {{ ternary $deploy.enabled true (eq (include "global-chart.isSet" (list $deploy "enabled")) "true") }}
```

**Numbers from values — never print them bare, never `toString` / `%v` them:**
```yaml
# WRONG: a values-file number is a float64; 10000000 renders as 1e+07
terminationGracePeriodSeconds: {{ $deploy.terminationGracePeriodSeconds }}
LIMIT: {{ toString $value | quote }}
# CORRECT: whole numbers print as digits, 1.5 stays 1.5, strings pass through
terminationGracePeriodSeconds: {{ include "global-chart.printScalar" $deploy.terminationGracePeriodSeconds }}
LIMIT: {{ include "global-chart.printScalar" $value | quote }}
```
A number that went through `toJson | fromJson` is a float64 too, whatever
`--set` made of it: a guard on `kindIs "float64"` after `fromJson` sees every
number (the `_render-helpers.tpl` header).

**Names — always `| quote`:**
```yaml
# WRONG: a role named "0", "1e3" or "true" reaches the API server as a number or a boolean
name: {{ $role.name }}
# CORRECT: whatever YAML would read, the name stays a string (issue #251)
name: {{ $role.name | quote }}
```
Generated names too: whether a name can be user-written is not a pattern.

**Namespace — on every object:**
```yaml
# WRONG: the object lands wherever the render is applied, apart from the ones that name it
metadata:
  name: {{ $depFullname | quote }}
# CORRECT: a `helm template` render keeps every object in one namespace (issue #323)
metadata:
  name: {{ $depFullname | quote }}
  namespace: {{ $root.Release.Namespace | quote }}
```

**Inheritance — use `isSet` to distinguish "not set" from "empty":**
```yaml
# WRONG: {} and [] are falsy, incorrectly inherits
{{- if not $job.field }}{{ $deploy.field }}{{- end }}
# WRONG: hasKey takes a null for a value, and the job inherits nothing
{{ hasKey $job "field" | ternary $job.field $deploy.field }}
# CORRECT: {} and [] stop the inheritance, a null inherits
{{ ternary $job.field $deploy.field (eq (include "global-chart.isSet" (list $job "field")) "true") }}
```

**An entry's presence — use `isNonEmptyEntry`, never the entry itself:**
```yaml
# WRONG: true on {image: null}, an empty entry, which then fails on its image
{{- if $deploy }}
# CORRECT: null, {} and a map of nulls only render nothing
{{- if include "global-chart.isNonEmptyEntry" $deploy }}
```
A workload, cronjob, hook, ExternalSecret, TriggerAuthentication or release
secret store entry is bound to `$deploy`, `$job`, `$secret`, `$auth` or
`$store`, and a walk over hooks goes
through `hookEntries`: `make lint-templates` checks those names, so an entry
bound to another one escapes it (issue #305).

**Never mutate `.Values`:**
```yaml
# WRONG:
{{- $_ := set $ing.annotations "key" "value" }}
# CORRECT:
{{- $annotations := deepCopy $ing.annotations }}
```

**Nil-safe nested access:**
```yaml
{{- $service := default (dict) $deploy.service }}
```

**Shared helpers that can return empty — wrap with `{{- with }}`:**
```yaml
{{- with (include "global-chart.renderFoo" $arg) }}{{- . | nindent N }}{{- end }}
```

**Shared helpers — use `-}}` trim before literal content:**
```yaml
{{- with . -}}
imagePullSecrets:
```

**Schema ↔ Template consistency:**
- Every field a template accesses must be declared in the schema
- Every schema field must be used by a template
- Run `make lint-chart` to verify the schema doesn't reject valid test values

**Error messages — `<values path>: <problem>`:**
```yaml
# WRONG: the entry named in prose, the path printed by hand
{{- fail (printf "PDB for workload '%s': set only one." $name) }}
# CORRECT: the path of the key holding the wrong value leads, from its single home
{{- fail (printf "%s.pdb: set only one." (include "global-chart.deploymentValuesPath" $name)) }}
```
The rule, where each path comes from, its two exceptions and the form a null
takes live in the `_validate-helpers.tpl` header (issues #190, #191): read it
before writing a `fail`. `make lint-templates` checks the shape.

**Adding a new helper:** place it in the appropriate domain file, not
`_helpers.tpl`, and give it a header comment carrying its rules — that header is
where the next reader looks

**Adding `merge` on `.Values` maps:** always `deepCopy` the first argument

**Adding a hook role:** add a row to the table in `hookAnnotations`
(`_hook-helpers.tpl`), never a new weight or delete-policy derivation at the call
site. The row is the enforcement: the two `fail` guards beside it exist because a
missing row renders a null annotation instead of stopping

**Every template must have a corresponding `*_test.yaml`** in
`charts/global-chart/tests/`

## Check scripts (`tests/*.py`)

A check reports every problem as a `    FAIL: <where>: <what>` line and exits 1,
and a pass as one `    OK:` line. Input it cannot read (a format that moved, a
tool that is missing or unauthenticated) is a FAIL naming what it expected,
never a traceback: a crash reads as a bug in the check, not as the finding.
A check proves it can fail: a probe or a fixture makes it go red once, a
check over a fixture directory goes red once per fixture (issue #292: one
mutation proved one fixture of six), and a mutation of a template goes through
`make mutate`, which wants the check green before the mutation and red after
it, a FROM that occurs exactly once, and restores the file (issue #288 read a
mutation's red as the code's). A known
limit carries `shortcut: <the limit>, <when to upgrade>`. `make lint-shell`
holds the shell side: a value piped onward goes through `printf '%s\n'`.

## Judgement rules

**A check that misreads a correct change is fixed, not routed around.** When a
template is right and a check fails on it, the fix goes in the check, with a
self-test case for what it misread. Rewriting the template into a form the
check does not see (another helper, another key name) leaves the defect for
the next change (issue #271: null-sweep's null stripping, met by a validator
rewritten off `isSet`).

**A review accounts for each behavioural requirement.** For each requirement
in the issue and agreed decisions, the reviewer identifies the test or other
concrete evidence that proves it, or reports it as unverified. A passing suite
alone is not evidence that a particular behaviour is covered.

**A closed passthrough surface mirrors two sources.** When the schema closes
a Kubernetes shape (ADR 0017), its bounds follow the API server's validation
(`pkg/apis/<group>/validation` in kubernetes/kubernetes) and the `required`
list of the published OpenAPI schema, which kubeconform reads. The two differ
where the API server defaults a field the OpenAPI schema requires
(`onPodConditions[].status`, issue #282); there the stricter holds, and the
description says why. A bound tighter than both is a choice its description
states.

**A bound an ADR decided names it in its description.** A `maxLength`,
`pattern` or `minimum` chosen by an ADR, rather than mirrored from the API
server, cites the ADR (and the issue that changed it) in the field's
description: whoever changes the bound reads the decision first. The review
asks for the citation on every bound the diff adds, removes or loosens
(issue #338 dropped the cap ADR 0008 chose, and amended it only afterwards).

**One home per enumeration.** A list of things that more than one template
reads (kinds, fields, ports, hooks, active targets) lives in one helper, and
every reader ranges over it: `l4RouteKinds`, `prereqCopyHooks`,
`servicePorts`, `hpaActiveTargets`. The same `dict "A" … "B" …` or the same
`range` written at two sites is the smell; the third kind added to one site
and not the other is the bug (issue #82 is the port version of it).
The schema holds the same rule: an `enum` that mirrors one API vocabulary
lives in one `$defs` every field using it references (`esoStoreKind`, issue
#317). Two enums equal by coincidence of the API (`whenDeleted` /
`whenScaled`) stay apart.

**A `$defs` description says what the value is.** Its users are its `$ref`s, a
grep away; a list of them in the description goes stale with the next `$ref`
(`dns1123Subdomain`, issue #317). Name a user only where the sharing is the
point (`httpRouteFields`, an `allOf` branch of two closed objects).

**A scenario grows; it keeps what it shows.** A lint scenario's header and
entries state a behaviour (an inheritance, a default, a handler). A change that
needs a new value on a node adds an entry beside them rather than overriding
one an existing entry demonstrates: the scenario would still render, and stop
showing what its header claims (#320: a hook given its own ServiceAccount
stopped showing the workload's).

**A change updates the text that states the old behaviour.** An ADR, a
CHANGELOG entry of `[Unreleased]`, a schema description or a fixture comment
that states what the change replaces is part of the change; the review greps
for the field and the rule it changed (ADR 0017 said "no `enum` on the
`kind`s" after #317 gave `storeRef.kind` one).

**Text names a kind only where it holds for that kind alone.** A `fail`
message, a schema description, NOTES or a comment that holds for every kind of
a `workloads` entry says *workload* (GLOSSARY); *Deployment*,
*StatefulSet* or *DaemonSet* only where the text is true of that kind alone
(`strategy`, the headless Service, `updateStrategy.rollingUpdate.maxSurge`). The kind in a message comes from `workloadKind`. The
helper names (`deploymentFullname`) and the schema `$defs` names keep theirs:
they are not part of the values API (ADR 0023).

**A rule that holds for every kind is tested on every kind.** A check or a
render path that reads a `workloads` entry whatever its kind gets a suite
case with `kind: StatefulSet` and one with `kind: DaemonSet` beside the
Deployment one: the kind changes the template's branches, and a rule tested on
one kind alone is assumed on the others (issue #216). `lint-templates`'
every-kind rule holds the coarse half: a template that reads a `workloads`
entry has one StatefulSet case at least. Which of its rules need a case on each
kind is the review's call.

**The path names the key that chose.** A `fail` leads with the values path
"as precise as the caller knows it" (the `_validate-helpers.tpl` header): when
one key picked the wrong value among several, the path ends on it
(`….backendRefs[0].portName:` when `portName` picked the port,
`….backendRefs[0]:` when nothing did and the default was taken).

**A guard the schema shadows is a fallback guard.** When the schema already
rejects a value and a template `fail` repeats it, the `fail` is what a user on
`--skip-schema-validation` sees, and it gets a `tests/bad-values/skip-schema/`
fixture. A change that moves which `fail` fires first gets a fixture with
both invalid fields, expecting the new first error; `make render
VALUES=<fixture> BASE=main SKIP_SCHEMA=1` shows the base firing the other, so
the fixture would go red on the old order. A helm-unittest case cannot hold the
order, since the schema rejects first (`lint-templates`' schema-alternative
rule, issue #265). The guard tests the presence the API server tests: `isSet`
for a field it rejects once non-nil, `{}` included (`rollingUpdate` beside
`OnDelete`, issue #296), truthiness for a list it rejects only non-empty
(`backendRefs` beside a `RequestRedirect`, as Gateway API's CEL rule reads
it). No check holds a guard to this: it is the reviewer's. `make null-sweep`
covers the scenarios; `make scenario-coverage` fails a map or list node no
scenario sets, and a type a node accepts that none uses. A map or list a
template reads goes in `valuesShape` (`_validate-helpers.tpl`),
and the sweep's type pass fails a raw error on one it misses (issue #235).

**A field a template reads is declared in the schema**, open surfaces
included, and `required` when the API server requires it (ADR 0017). A
template that reads a field off an item the schema leaves open (a container's
`name`, read by `validatePodFailurePolicy`) adds the field to the schema in
the same change: undeclared, it passes the schema in any type and fails only
at apply (issue #285). `null-sweep-preflight` holds the `required` fields of
`nullItemFields` to this; a field a template reads inline is the reviewer's.

**A mirror of the schema is held to it by a check.** A helper or script that
restates what `values.schema.json` declares — `$kindOnly`, `valuesShape`,
the probe `$handlers` — ships with a check that fails when the two diverge
(`lint-templates`' kind-fields and probe-handlers rules, `make
null-sweep-preflight`'s schema check, also run by `make null-sweep`). A mirror built from what
the scenarios happen to set misses the forms none of them uses: `valuesShape`
read an `imagePullSecrets` item as a map only, and the string form failed
every render (issue #235).

**A null means one thing per kind of node** (issue #198):

- a null **map value** is unset, as Helm itself reads it: a key the chart
  defaults takes its default (`enabled`, `create`, the `inherit*` toggles, a
  job's inherited fields, the enums with a default), a map entry
  (`httpRoutes.x`, like `workloads.x`) renders nothing, and a map whose keys
  are all null renders, and is validated, as the map left out
  (`{httpGet: null}` is no probe, issue #288). A passthrough surface goes to
  the manifest through `passthroughYaml`, never a bare `toYaml`: `key: null`
  is not absent to the API server, which writes `""` or `"0"` (issue #294).
  The surface itself, all of its keys null, is the surface left out; an
  inherited one is tested with `isSetPassthrough`, so it inherits, and a
  surface written `{}` stays a value and stops the fallback. A map nested in a
  surface that its nulls empty stays, as `{}`: in Kubernetes `{}` is not
  absent (`labelSelector: {}` selects every pod, an absent one none), and `{}`
  is what the API server made of it before. A value is validated as it
  renders: the probe's handler check reads the probe without its nulls.
  "Set" has one home, `isSet`;
  `hasKey` alone hands the null on. Numbers are the exception: a null number
  the chart renders as written through `printScalar` fails naming its key
  (issue #191), even as the only key of its map: beside
  `type: RollingUpdate`, `rollingUpdate: {partition: null}` fails naming
  `partition` rather than counting as `rollingUpdate` left out. A number the
  chart reads through `isSet`, to give it a default (a Service or backend
  `port`, 80; a hook's `weight`, 10) or to leave it out (an extraPorts
  `nodePort`), is not one: its null is unset like any map value (issue #303).
  A number in a map rendered whole (a probe's timings, issue #288) is a map
  value like any other;
  ConfigMap and Secret data are the other: they render verbatim, so a null
  `configMap.<KEY>` or `secret.<KEY>` fails naming it (`rejectNullDataValue`)
  and a null inside a structured value is written as the user wrote it. An
  entry left out and an empty one render alike, but a reference to an empty
  entry fails naming it (*Empty entry* in `GLOSSARY.md`), where one to an
  entry left out may name a resource outside the chart (a KEDA
  `authenticationRef`, issue #305). `make null-sweep` renders every null map
  value a scenario sets beside the key removed, and the two must match: both
  failing, whatever the message, or rendering the same manifests; the
  exceptions above, and the required fields below, are its `EXCEPTIONS`
  table, each row naming its class (issue #294);
- a null **list item** fails, anywhere, passthrough lists included:
  `rejectNullInLists`, run over all of `.Values` by `validateNullItems`;
- a null in a **required field** of an item the chart reads fails:
  `rejectNullItems` with its `required` fields — in `validateNullItems` for
  the lists more than one template reads, in the template itself for a list
  only it reads.

A helper reading such a list skips the item it cannot read
(`isNamedEntry`, `kindIs "map"`) instead of reading through it: the error is
then the validator's, whatever order Helm renders the templates in.

**A validator's `fail` is tested in the suite of `validate/validate.yaml`.**
A helm-unittest suite renders only the templates its `templates:` lists, so a
`failedTemplate` case in `workload_test.yaml` never sees a check that runs in
`validate/validate.yaml`: the case passes or fails on something else. A check
moved from a template into a validator takes its cases to `validate_test.yaml`
(issue #221 moved them twice).

**An agreed `fail` message is asserted whole.** When an issue or its
decisions fix a message's wording, one `failedTemplate` case matches the full
text through its end (`...highest\\.$`): a prefix match lets the wording drift unseen
(issue #285 added a clause no test saw).

**A rule the API server enforces is checked against the API server.** A CEL
rule of a CRD (Gateway API's `RequestRedirect` without `backendRefs`) is
invisible to helm-unittest and kubeconform, and so is a rule between fields of
a core kind (a StatefulSet's `rollingUpdate` with `OnDelete`, two pod volumes
of one name). When the chart renders a new kind, or a new combination of
fields, a `TEST_CASES` scenario renders it (`make e2e-dryrun` sends every
scenario) and a new route kind joins `GATEWAY_ROUTE_KINDS`; when the chart can
tell the combination is invalid at render time, it fails there too, naming the
key.

**A key is deprecated for a minor, then removed in a major with a `fail`
naming its replacement** (ADR 0022, issue #205). The rule covers the keys and
formats a values author writes; a new `fail` on values that never worked, or
a raised version floor, is a Breaking change with a migration guide and no
deprecation. A new `fail` that no values the last release accepted can reach,
because it reads a key or a kind that is new, is not: the comment directly
before it says so, `not Breaking: <reason>`, and `make lint-release` leaves it
out of its count. One `fail` per rule: rules are not folded into one call to
keep the count down. Skipping phase 1 takes an ADR of its own (ADR 0023).

1. **Deprecated**, for at least one released minor: the key keeps working.
   `NOTES.txt` lists every values path that uses it and names the
   replacement; the schema description of the key, or of the surface
   declaring it, says `deprecated, removed in X.0.0, issue #N`; the CHANGELOG
   lists it under *Deprecated* with an **Action:**.
2. **Removed** in the major: a template `fail`, leading with the path of the
   removed key itself: `<values path>: removed in X.0.0, use <replacement>`.
   When the replacement does not fit one line, the message names it and links
   the release's *Migration guide* in `CHANGELOG.md`, built from
   `.Chart.Home`. The schema keeps the key declared with no constraint, only a
   description saying `removed in X.0.0, issue #N`, where `#N` is the
   deprecation issue, as in phase 1: a schema rejection prints the path but
   never the replacement, so any value, of any type, must reach the `fail`.
   The `NOTES.txt` warning and the deprecation wording go, and so does every
   other mention of the key as current: README, `values.yaml`, `GLOSSARY.md`,
   and an ADR, amended inline (`*Amended by issue #N:*`). A
   `tests/bad-values/fail/` fixture asserts the message.
3. **Gone** at the next major: the `fail`, the schema declaration and the
   fixture go together.
