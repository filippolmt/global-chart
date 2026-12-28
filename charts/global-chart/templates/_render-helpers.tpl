{{/*
Rendering helpers for global-chart: blocks shared by more than one template, so
each is written once. Rules of the file:
- Every scalar printed from values goes through printScalar (below, issue #132).
  A helper that returns JSON hands its numbers back as float64, so its caller
  prints them through printScalar too.
- A helper that can render nothing is wrapped by its caller in {{- with }}.
- The ConfigMap/Secret data bodies are shared with the hook-prerequisite copies
  (ADR 0005); the ExternalSecret spec with its copy (ADR 0007).
- The primary port has one source per side: servicePrimaryPort for the Service,
  containerPorts for the pod (issue #82).
*/}}

{{/*
Print a scalar read from values. The rule: every number printed from values
goes through this helper — never a bare {{ $x.field }}, never toString or
printf "%v" of a values-derived scalar, and never a site-local int64/%d
(jobSpecVerbatimFields included, issue #132). The rule is about printing: a
cast used only to compute (the hook weight arithmetic in _hook-helpers.tpl) is
outside it: the int64 such a cast produces already prints in plain digits. Integer fields print it as is,
string fields pipe it to quote.
Why: Helm reads a number from a values file as a float64, and the template
default format (toString and printf "%v" alike) prints a float64 in exponent
notation from a million upward. In an integer field, 10000000 renders as 1e+07,
which the schema accepts, helm lint passes and the API server rejects. In a
string field it is worse: LIMIT: 10000000 in a ConfigMap renders "1e+07", the
API server accepts it and the application silently reads the wrong value.
--set parses the same number as an int64, so testing with --set hides the
defect; the values file is how the chart is normally used. A port read back
through fromJson is a float64 too. toYaml goes through JSON encoding and is
unaffected, so a block rendered with toYaml needs nothing.
Contract, by kind of value:
- string: returned unchanged, unquoted. Int-or-string fields (pdb
  minAvailable/maxUnavailable, Service targetPort) keep "50%" as 50% and a
  named targetPort as its name. A string YAML could read as another type
  ("1e3", "on") is the caller's to quote: service.yaml quotes a named
  targetPort (issue #251).
- float64 with no fractional part, within int64 range: %d after int64, so
  10000000 prints as 10000000.
- any other number (1.5, a float64 beyond int64 range, an int from --set or a
  template literal): toString. 1.5 stays 1.5 — never truncated. A float64
  beyond ±9.2e18 keeps Go's exponent form: int64 cannot hold it, and a YAML
  number that large has already lost its low digits to float64 anyway.
- bool: toString, true/false as before.
- nil: fails. A null that reaches a printed field would otherwise render as
  "<nil>" (toString) or 0 (int64) — a value the user never wrote. The schema
  rejects it; under --skip-schema-validation (tests/bad-values/skip-schema/) a
  null in a key the chart gives no default survives the values merge.
Two forms. A value read straight from values is passed with its path,
(dict "value" $v "errCtx" "<values path>"), and a null fails through
rejectNull naming it (issue #191). A value the chart computed is passed bare:
its helper never hands a null on — servicePrimaryPort and resolveBackend read
it as the key left out (issue #303), rejectNullDataValue fails naming it — so
a null reaching the bare form is a chart bug, and says so. A value read from
values that a validator has already checked prints bare too: an extraPorts
port and targetPort, required fields of the item (nullItemFields). The dict
form is unambiguous: a scalar is never a map.
Maps and slices are not scalars: callers render them with passthroughYaml.
Usage: {{ include "global-chart.printScalar" (dict "value" $deploy.revisionHistoryLimit "errCtx" (printf "%s.revisionHistoryLimit" $errCtx)) }}
       {{ include "global-chart.printScalar" $primary.port }}
*/}}
{{- define "global-chart.printScalar" -}}
{{- $v := . -}}
{{- if kindIs "map" . -}}
  {{- $v = .value -}}
  {{- include "global-chart.rejectNull" (dict "value" $v "errCtx" (required "printScalar: errCtx is required with the dict form" .errCtx)) -}}
{{- end -}}
{{- if kindIs "invalid" $v -}}
{{- fail "printScalar: a null reached a computed field with no values path, a chart bug: the helper that computed it must reject the null, naming the key." -}}
{{- else if and (kindIs "float64" $v) (eq (floor $v) $v) (lt $v 9.2e18) (gt $v -9.2e18) -}}
{{- printf "%d" (int64 $v) -}}
{{- else -}}
{{- toString $v -}}
{{- end -}}
{{- end }}

{{/*
Whether a values key is set: present and not null (issue #198). The single
home of "set", for every default the chart applies to a key (`enabled`, the
inherit* toggles, a job's inherited fields, the string enums with a default):
a null is unset, as Helm itself reads a null in values, so the default
applies. hasKey alone takes a null as a value and hands it on, where it reads
as false or "". Numbers keep their own rule: printScalar fails a null naming
its key (issue #191).
Returns "true" or "".
Usage: {{ ternary $deploy.enabled true (eq (include "global-chart.isSet" (list $deploy "enabled")) "true") }}
*/}}
{{- define "global-chart.isSet" -}}
{{- $map := index . 0 -}}
{{- $key := index . 1 -}}
{{- if and (kindIs "map" $map) (hasKey $map $key) (not (kindIs "invalid" (index $map $key))) -}}true{{- end -}}
{{- end }}

{{/*
Drop every null map value from a map or list, at any depth, in place (issue
#294): a null map value is unset, so a passthrough surface renders as with the
key removed. Written to the API server, `key: null` is not absent: a string
becomes "", a quantity "0". A map the drop empties stays, as `{}`: that is what
removing its keys leaves, and what the API server made of it before, and in
Kubernetes `{}` is not absent (`labelSelector: {}` selects every pod, an absent
one none). Only the surface itself, all of its keys null, counts as left out
(passthroughYaml, isSetPassthrough). List items are left alone, a null one
included: validateNullItems fails it. Mutates its argument, hence the name:
pass a deepCopy.
Usage: {{- $clean := deepCopy $x }}{{- include "global-chart.dropNullsInPlace" $clean }}
*/}}
{{- define "global-chart.dropNullsInPlace" -}}
{{- if kindIs "map" . -}}
  {{- $m := . -}}
  {{- range $k, $v := $m -}}
    {{- if kindIs "invalid" $v -}}{{- $_ := unset $m $k -}}
    {{- else -}}{{- include "global-chart.dropNullsInPlace" $v -}}{{- end -}}
  {{- end -}}
{{- else if kindIs "slice" . -}}
  {{- range . -}}{{- include "global-chart.dropNullsInPlace" . -}}{{- end -}}
{{- end -}}
{{- end }}

{{/*
toYaml of a value without its null map values (dropNullsInPlace, on a copy),
whatever is left: an explicit [] or {} renders as written, a null as null. For
a key the template always writes (an ExternalSecret's dataFrom, a route's
parentRefs) and for a hash that must not move when there is no null
(checksum/mounted-config-files). The single home of the copy-and-drop.
Usage: {{- include "global-chart.toYamlWithoutNulls" $rt.parentRefs | nindent 4 }}
*/}}
{{- define "global-chart.toYamlWithoutNulls" -}}
{{- if kindIs "invalid" . -}}
{{- toYaml . -}}
{{- else -}}
{{- $v := deepCopy . -}}
{{- include "global-chart.dropNullsInPlace" $v -}}
{{- toYaml $v -}}
{{- end -}}
{{- end }}

{{/*
The YAML of a passthrough surface without its null map values
(toYamlWithoutNulls), or nothing when nothing is left: a surface whose keys
are all null renders as the surface left out, and so do {} and [], as `with`
read them before. The caller wraps it in {{- with }} in place of `with` +
toYaml. A caller that needs the cleaned map itself, to merge it, reads it back
with fromYaml: its numbers come back as float64, so it renders them with
toYaml, never printScalar's bare form.
Usage: {{- with include "global-chart.passthroughYaml" $deploy.affinity }}
*/}}
{{- define "global-chart.passthroughYaml" -}}
{{- with . -}}
{{- $yaml := include "global-chart.toYamlWithoutNulls" . -}}
{{- if not (has $yaml (list "{}" "[]")) -}}{{- $yaml -}}{{- end -}}
{{- end -}}
{{- end }}

{{/*
isSet for an inherited passthrough surface (issue #294): a map whose keys are
all null is unset too, as the map left out, so the job inherits the
workload's (nodeSelector, affinity, the security contexts, dnsConfig,
resources' defaults). An explicit {} or [] stays set and stops the fallback.
Not isSet itself: a map the chart reads key by key keeps its own rule, such as
rollingUpdate: {partition: null}, which fails naming partition (issue #191).
Usage: {{ ternary $job.affinity $deploy.affinity (eq (include "global-chart.isSetPassthrough" (list $job "affinity")) "true") }}
*/}}
{{- define "global-chart.isSetPassthrough" -}}
{{- if eq (include "global-chart.isSet" .) "true" -}}
{{- $v := index (index . 0) (index . 1) -}}
{{- if or (not (kindIs "map" $v)) (empty $v) (include "global-chart.passthroughYaml" $v) -}}true{{- end -}}
{{- end -}}
{{- end }}

{{/*
Fail on a null read from values, naming its path: the single home of the
message, read by printScalar's dict form and rejectNullItems among others. A
null is a value nobody wrote: printed, it becomes "<nil>" or 0.
rejectNullDataValue keeps its own wording for the ConfigMap/Secret maps, which
hold strings only. Renders nothing when the value is set.
Usage: {{- include "global-chart.rejectNull" (dict "value" $v "errCtx" "workloads.web.revisionHistoryLimit") -}}
*/}}
{{- define "global-chart.rejectNull" -}}
{{- if kindIs "invalid" .value -}}
{{- fail (printf "%s: null, a value nobody wrote. Set a value — \"\" for an empty string — or remove the key." .errCtx) -}}
{{- end -}}
{{- end }}

{{/*
Whether a list item is an entry the chart can read by name: a map whose name
is a string (issue #198). The single home of the skip the readers of a named
list apply — externalSecrets refs, mountedConfigFiles, rbacs.roles — so a null
item, or a null name, reaches only validateNullItems, which reports it with
its path. Returns "true" or "".
Usage: {{- if include "global-chart.isNamedEntry" $ref }}
*/}}
{{- define "global-chart.isNamedEntry" -}}
{{- if and (kindIs "map" .) (kindIs "string" .name) -}}true{{- end -}}
{{- end }}

{{/*
Fail unless the workload a values key names is one that is not an empty entry
(issue #305): "which is empty" when its entry is null, {} or of nulls only,
"which does not exist" when there is none. The single home of both messages,
for every reference to a workload by name (a route backend, fromWorkload).
Renders nothing when the workload is there.
Usage: {{- include "global-chart.requireWorkloadEntry" (dict "root" $root "name" $ref.workload "errCtx" "httpRoute.rules[0].backendRefs[0].workload") -}}
*/}}
{{- define "global-chart.requireWorkloadEntry" -}}
{{- $errCtx := required "requireWorkloadEntry: errCtx is required (the values path of the reference)" .errCtx -}}
{{- $workloads := default (dict) .root.Values.workloads -}}
{{- if not (include "global-chart.isNonEmptyEntry" (index $workloads .name)) -}}
  {{- if hasKey $workloads .name -}}
    {{- fail (printf "%s: references workload '%s', which is empty: an empty workloads entry renders nothing. Fill the entry, or drop the reference." $errCtx .name) -}}
  {{- end -}}
  {{- fail (printf "%s: references workload '%s', which does not exist in .Values.workloads" $errCtx .name) -}}
{{- end -}}
{{- end }}

{{/*
Whether an entry of a values map of named resources — a workload, a hook, a
cronjob, an ExternalSecret, a TriggerAuthentication, a release secret store —
is one (issue #305): a map with a key that is not null. Null, {} and a map
of nulls only are an *empty entry* (GLOSSARY.md), the entry left out: it
renders nothing, and a reference to it fails as empty. A key holding {} is not null, so
{image: {}} is an entry. The single presence test of those entries: a bare
`if $deploy` is true on a map of nulls (lint-templates rejects it).
Returns "true" or "".
Usage: {{- if include "global-chart.isNonEmptyEntry" $deploy }}
*/}}
{{- define "global-chart.isNonEmptyEntry" -}}
{{- $set := false -}}
{{- if kindIs "map" . -}}
{{- range $v := . -}}{{- if not (kindIs "invalid" $v) -}}{{- $set = true -}}{{- end -}}{{- end -}}
{{- end -}}
{{- if $set -}}true{{- end -}}
{{- end }}

{{/*
Fail on a null item of a list read from values, naming its index (issue #198):
`<errCtx>[<i>]: null`, and on a null in one of the item's required fields,
`<errCtx>[<i>].<field>: null`, through rejectNull. A null item is a value
nobody wrote — a YAML `-` with nothing after it — and the schema rejects it;
under --skip-schema-validation this is what names it, before a template reads
a field off it and dies on a nil pointer naming a template line. Renders
nothing when every item is set.
Usage: {{- include "global-chart.rejectNullItems" (dict "list" $hosts "errCtx" "ingress.hosts" "required" (list "host")) -}}
*/}}
{{- define "global-chart.rejectNullItems" -}}
{{- $errCtx := .errCtx -}}
{{- $required := default (list) .required -}}
{{- range $i, $item := (default (list) .list) -}}
  {{- $itemCtx := printf "%s[%d]" $errCtx $i -}}
  {{- include "global-chart.rejectNull" (dict "value" $item "errCtx" $itemCtx) -}}
  {{- if kindIs "map" $item -}}
    {{- range $field := $required -}}
      {{- if hasKey $item $field -}}
        {{- include "global-chart.rejectNull" (dict "value" (index $item $field) "errCtx" (printf "%s.%s" $itemCtx $field)) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
The Kubernetes kind a workloads entry renders as (ADR 0020): its own kind, or
Deployment. The one home of that default, read by workload.yaml, hpa.yaml,
scaledobject.yaml and, through isStatefulSet and isDaemonSet, by service.yaml,
replicaFloor and the validators.
Usage: {{ include "global-chart.workloadKind" $deploy }}
Input: the workload map; every caller reads it after deploymentEnabled.
*/}}
{{- define "global-chart.workloadKind" -}}
{{- ternary .kind "Deployment" (eq (include "global-chart.isSet" (list . "kind")) "true") -}}
{{- end }}

{{/*
The replica owner of a workloads entry (GLOSSARY, ADR 0003, ADR 0012) and the
fewest pods it keeps. The one home of whether the workload keeps spec.replicas
(workload.yaml) and of the floor a PDB is measured against
(validatePdbEvictions, issue #216). Whether an HPA or a ScaledObject renders,
and whether both are enabled at once, stay with hpa.yaml, scaledobject.yaml and
validateAutoscalingConflict: this helper takes the HPA first and cannot see a
conflict.
- "workload": replicaCount, or 2 when absent;
- "hpa": autoscaling.minReplicas (hpa.yaml fails it when absent);
- "keda": keda.minReplicaCount, or 0 when absent, KEDA's own default;
- "nodes": a DaemonSet has no replica owner, its count follows the nodes
  (issue #215). `count` is null: no spec.replicas, and no floor to read.
`count` is the value as values carry it, a null included: printScalar at the
reader fails it naming `path`, the key that set it. `default` is true when no
key set it, so a message names the default, not a key the user never wrote.
Usage: {{- $floor := include "global-chart.replicaFloor" (dict "deploy" $deploy "errCtx" $errCtx) | fromJson }}
Returns: JSON {"owner": …, "count": …, "path": …, "default": …}.
*/}}
{{- define "global-chart.replicaFloor" -}}
{{- $deploy := .deploy -}}
{{- $hpa := default (dict) $deploy.autoscaling -}}
{{- $keda := default (dict) $deploy.keda -}}
{{- if include "global-chart.isDaemonSet" $deploy -}}
{{- dict "owner" "nodes" "count" nil "path" (printf "%s.kind" .errCtx) "default" false | toJson -}}
{{- else if $hpa.enabled -}}
{{- dict "owner" "hpa" "count" $hpa.minReplicas "path" (printf "%s.autoscaling.minReplicas" .errCtx) "default" false | toJson -}}
{{- else if $keda.enabled -}}
{{- dict "owner" "keda" "count" (ternary $keda.minReplicaCount 0 (hasKey $keda "minReplicaCount")) "path" (printf "%s.keda.minReplicaCount" .errCtx) "default" (not (hasKey $keda "minReplicaCount")) | toJson -}}
{{- else -}}
{{- dict "owner" "workload" "count" (ternary $deploy.replicaCount 2 (hasKey $deploy "replicaCount")) "path" (printf "%s.replicaCount" .errCtx) "default" (not (hasKey $deploy "replicaCount")) | toJson -}}
{{- end -}}
{{- end }}

{{/*
Whether a workloads entry renders a StatefulSet: the one home of the
comparison every StatefulSet-only branch makes. Returns "true" or "".
Usage: {{- if include "global-chart.isStatefulSet" $deploy }}
*/}}
{{- define "global-chart.isStatefulSet" -}}
{{- if eq (include "global-chart.workloadKind" .) "StatefulSet" -}}true{{- end -}}
{{- end }}

{{/*
Whether a workloads entry renders a DaemonSet (issue #215), as isStatefulSet
above. Returns "true" or "".
Usage: {{- if include "global-chart.isDaemonSet" $deploy }}
*/}}
{{- define "global-chart.isDaemonSet" -}}
{{- if eq (include "global-chart.workloadKind" .) "DaemonSet" -}}true{{- end -}}
{{- end }}

{{/*
The names of the volumes a pod declares before its claim templates and its
externalSecrets volumes: every volumes entry, and the volumes its
mountedConfigFiles generate (a workload's only: a job has none). Fails when
a volumes entry takes the name of another or of a generated volume (issue
#214): the API server would reject the pod at apply time. Two files of one
name are validateNameCollisions' to report. A claim template becomes a pod
volume of its own name, so validateStatefulSets checks each against these,
and resolveExternalSecretRefs checks each externalSecrets volume against the
map. An unnamed volumes entry is skipped (isNamedEntry): its null is
validateNullItems' to report.
Usage: {{ $names := include "global-chart.podVolumeNames" (dict "values" $deploy "errCtx" $errCtx) | fromJson }}
Params:
  values - the workload or job map that declares the volumes
  errCtx - its values path, which leads every path below
Output: JSON map of volume name to the values path that declares it.
*/}}
{{- define "global-chart.podVolumeNames" -}}
{{- $errCtx := .errCtx -}}
{{- $names := dict -}}
{{- $mcf := default (dict) .values.mountedConfigFiles -}}
{{- range $i, $f := (default (list) $mcf.files) -}}
  {{- if include "global-chart.isNamedEntry" $f -}}
  {{- $_ := set $names (include "global-chart.mountedFileVolumeName" (dict "fileName" $f.name)) (printf "%s.mountedConfigFiles.files[%d]" $errCtx $i) -}}
  {{- end -}}
{{- end -}}
{{- range $i, $b := (default (list) $mcf.bundles) -}}
  {{- $_ := set $names (include "global-chart.mountedBundleVolumeName" (dict "bundleIndex" $i)) (printf "%s.mountedConfigFiles.bundles[%d]" $errCtx $i) -}}
{{- end -}}
{{- range $i, $v := (default (list) .values.volumes) -}}
  {{- if include "global-chart.isNamedEntry" $v -}}
  {{- $path := printf "%s.volumes[%d]" $errCtx $i -}}
  {{- if hasKey $names (toString $v.name) -}}
    {{- fail (printf "%s: declares the pod volume '%s', which %s already declares, and a pod holds one volume per name. Rename the volumes entry." $path $v.name (index $names (toString $v.name))) -}}
  {{- end -}}
  {{- $_ := set $names (toString $v.name) $path -}}
  {{- end -}}
{{- end -}}
{{- $names | toJson -}}
{{- end }}

{{/*
Render a single volume entry: { name, <any-k8s-volume-source> }, verbatim but
for the name. $defs/volumes stays open (ADR 0017) and requires a non-empty
name, so the required below fires only under --skip-schema-validation, where a
fixture in tests/bad-values/skip-schema/ holds it. errCtx is the values path of
the entry, <owner>.volumes[<i>], which leads every fail message (issue #190).
A volume with nothing but its name, a null source included, fails naming its
path (issue #300): the API server would make it an emptyDir in
silence, so a volume whose configMap key was dropped would mount an empty
directory. Only a key whose value is a map counts as a source: a scalar one,
such as the legacy `type: emptyDir` (issue #236), does not. The schema cannot
say it: the volume sources are open (ADR 0017).
Usage: {{ include "global-chart.renderVolume" (dict "volume" $v "errCtx" (printf "%s.volumes[%d]" $errCtx $i)) }}
*/}}
{{- define "global-chart.renderVolume" -}}
{{- $vol := .volume -}}
{{- $path := required "renderVolume: errCtx is required (the values path of the volume)" .errCtx -}}
{{- $name := required (printf "%s: a volume needs a 'name'" $path) $vol.name -}}
{{- /* a source of nulls only stays, as {} (dropNullsInPlace): emptyDir: {medium: null} is emptyDir: {} */ -}}
{{- $clean := deepCopy $vol -}}
{{- include "global-chart.dropNullsInPlace" $clean -}}
{{- $source := omit $clean "name" -}}
{{- $hasSource := false -}}
{{- range $source -}}{{- if kindIs "map" . -}}{{- $hasSource = true -}}{{- end -}}{{- end -}}
{{- if not $hasSource -}}
{{- fail (printf "%s: names no volume source; set one, such as emptyDir: {} or configMap: {name: ...}" $path) -}}
{{- end -}}
- name: {{ $name | quote }}
{{- toYaml $source | nindent 2 }}
{{- end }}

{{/*
Every owner of a pod spec the release renders, in both scopes, as a JSON list
of {path, kind, spec}: each enabled workload (kind "workload"), then every
non-empty hook and cronjob — root-level, and those of each enabled workload —
with their values path from deploymentValuesPath / jobValuesPath. The single
home of that enumeration, read by validateNullItems: a
disabled workload and an empty job render nothing, so neither reads them.
The specs come back through JSON: numbers are float64 (see the file header).
Usage: {{- range (include "global-chart.podSpecOwners" . | fromJsonArray) }}
*/}}
{{- define "global-chart.podSpecOwners" -}}
{{- $scopes := list (dict "hooks" .Values.hooks "cronJobs" .Values.cronJobs "deployName" "") -}}
{{- $out := list -}}
{{- range $name, $deploy := (default (dict) .Values.workloads) -}}
  {{- if eq (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- $out = append $out (dict "path" (include "global-chart.deploymentValuesPath" $name) "kind" "workload" "spec" $deploy) -}}
    {{- $scopes = append $scopes (dict "hooks" $deploy.hooks "cronJobs" $deploy.cronJobs "deployName" $name) -}}
  {{- end -}}
{{- end -}}
{{- range $scope := $scopes -}}
  {{- range (include "global-chart.hookEntries" $scope.hooks | fromJsonArray) -}}
    {{- $out = append $out (dict "path" (include "global-chart.jobValuesPath" (dict "kind" "hook" "deploymentName" $scope.deployName "hookType" .hookType "jobName" .name)) "kind" "hook" "spec" (index $scope.hooks .hookType .name)) -}}
  {{- end -}}
  {{- range $jobName, $job := (default (dict) $scope.cronJobs) -}}
    {{- if include "global-chart.isNonEmptyEntry" $job -}}
      {{- $out = append $out (dict "path" (include "global-chart.jobValuesPath" (dict "kind" "cronjob" "deploymentName" $scope.deployName "jobName" $jobName)) "kind" "cronjob" "spec" $job) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end }}

{{/*
Render imagePullSecrets block. Accepts a list of strings or objects with "name" key.
Every scope holds its items to $defs/imagePullSecret in the schema (issue #158),
so an item here is one of the two.
Usage: {{ include "global-chart.renderImagePullSecrets" $listOrNil }}
Returns empty string if list is nil/empty.
*/}}
{{- define "global-chart.renderImagePullSecrets" -}}
{{- with . -}}
imagePullSecrets:
  {{- range . }}
    {{- /* A null item is validateNullItems' to report, with its path */}}
    {{- if kindIs "string" . }}
  - name: {{ . | quote }}
    {{- else if kindIs "map" . }}
  - name: {{ .name | quote }}
    {{- end }}
  {{- end }}
{{- end }}
{{- end }}

{{/*
Render dnsConfig block from a dnsConfig dict.
Usage: {{ include "global-chart.renderDnsConfig" $dnsConfigDict }}
Returns empty string if no nameservers/searches/options are set.
*/}}
{{- define "global-chart.renderDnsConfig" -}}
{{- $dnsConfig := default (dict) . -}}
{{- if or $dnsConfig.nameservers $dnsConfig.searches $dnsConfig.options -}}
dnsConfig:
  {{- if $dnsConfig.nameservers }}
  nameservers:
    {{- range $dnsConfig.nameservers }}
    - {{ . | quote }}
    {{- end }}
  {{- end }}
  {{- if $dnsConfig.searches }}
  searches:
    {{- range $dnsConfig.searches }}
    - {{ . | quote }}
    {{- end }}
  {{- end }}
  {{- if $dnsConfig.options }}
  options:
    {{- range $dnsConfig.options }}
    {{- /* A null item is validateNullItems' to report */}}
    {{- if kindIs "map" . }}
    - name: {{ .name | quote }}
      {{- /* Set means present and not null: 0 and "" are values */}}
      {{- if not (kindIs "invalid" .value) }}
      value: {{ include "global-chart.printScalar" .value | quote }}
      {{- end }}
    {{- end }}
    {{- end }}
  {{- end }}
{{- end }}
{{- end }}

{{/*
Render resources block with defaults fallback.
Usage: {{ include "global-chart.renderResources" (dict "resources" $job.resources "hasResources" (eq (include "global-chart.isSetPassthrough" (list $job "resources")) "true") "defaults" $root.Values.defaults) }}
When hasResources is true and resources is empty ({}), no resources block is rendered (explicit override to clear defaults).
When hasResources is false (key absent, null, or a map of nulls only: isSetPassthrough), defaults.resources is used as fallback.
Either one is rendered without its null map values (passthroughYaml).
*/}}
{{- define "global-chart.renderResources" -}}
{{- $res := ternary .resources (default (dict) .defaults).resources (default false .hasResources) -}}
{{- with include "global-chart.passthroughYaml" $res -}}
resources:
  {{- . | nindent 2 }}
{{- end }}
{{- end }}

{{/*
Render the annotations of one resource: global.commonAnnotations merged with the
resource's own, the resource's own winning on a shared key.
Usage: {{- with (include "global-chart.renderAnnotations" (dict "root" $root "own" $sa.annotations)) }}
Returns the "key: value" lines at indent 0, or empty string when both sides are
empty; the caller owns the "annotations:" key and its nindent.
The merge is the point, not a convenience: emitting the two sources as two
concatenated blocks puts a shared key in the manifest twice. Helm's parser is not
strict and takes the last one, so the precedence happens to come out right, but
kubeconform -strict rejects the manifest outright. Never concatenate.
`mergeOverwrite`, not `merge`: sprig's `merge` treats an empty destination value as
absent, so a per-resource annotation deliberately blanked to "" would lose to the
global one — the precedence would hold for every value but that one.
The three helm.sh/hook* keys the chart emits itself are dropped from the merged map
(ADR 0004): hook.yaml renders them right after this block, so leaving a values-supplied
copy in would put the key in the manifest twice — the very defect this helper removes —
and the chart owns them either way. helm.sh/hook-output-log-policy is not dropped: the
chart never emits it, so there is nothing to collide with.
Both maps are merged without their null values (passthroughYaml, issue #294): a
null own annotation is unset and leaves the common one, or the chart's checksum
merged into podAnnotations, in place, as the key removed.
*/}}
{{- define "global-chart.renderAnnotations" -}}
{{- $common := (include "global-chart.passthroughYaml" (default (dict) .root.Values.global).commonAnnotations | fromYaml) -}}
{{- $merged := mergeOverwrite $common (include "global-chart.passthroughYaml" .own | fromYaml) -}}
{{- with omit $merged "helm.sh/hook" "helm.sh/hook-weight" "helm.sh/hook-delete-policy" -}}
{{- toYaml . -}}
{{- end -}}
{{- end }}

{{/*
A workload's own annotations, as JSON, for renderAnnotations' `own`: its
`annotations` unchanged, plus — when reloader.externalSecrets is on (issue #175,
ADR 0016) — secret.reloader.stakater.com/reload listing the targets of its
referenced externalSecrets. Single home of "the field is on" and of its one
failure: on, with nothing referenced, is a silent no-op the chart can see, so it
fails the render, as ADR 0012 rules for autoscaling.
The targets come from the resolveExternalSecretRefs `targets`, never from
values: the generated names are not a public interface (ADR 0007). Reloader
reads each entry as an anchored regex, so each goes through regexQuoteMeta.
A reload list the user set — in `annotations` and in the common annotations
alike — is kept, entry by entry, and the targets are appended: "the user wins"
would drop the targets in silence, "own wins over common" a shared list. A
target the user already listed, quoted or bare, is not listed twice.
Params:
  root   - chart context
  deploy - the workload's values
  name   - the workload's key, for the fail message
  es     - its resolveExternalSecretRefs result
Usage: {{- $own := include "global-chart.deploymentOwnAnnotations" (dict "root" $root "deploy" $deploy "name" $name "es" $es) | fromJson }}
*/}}
{{- define "global-chart.deploymentOwnAnnotations" -}}
{{- $own := deepCopy (default (dict) .deploy.annotations) -}}
{{- if (default (dict) .deploy.reloader).externalSecrets -}}
  {{- if not .es.targets -}}
    {{- fail (printf "%s.reloader.externalSecrets: true, but the workload references no externalSecrets, so Reloader has no Secret to watch. Reference an externalSecrets entry or disable the field." (include "global-chart.deploymentValuesPath" .name)) -}}
  {{- end -}}
  {{- $key := "secret.reloader.stakater.com/reload" -}}
  {{- $common := default (dict) (default (dict) .root.Values.global).commonAnnotations -}}
  {{- $names := list -}}
  {{- range (concat (splitList "," (default "" (index $common $key))) (splitList "," (default "" (index $own $key)))) -}}
    {{- with trim . -}}{{- $names = append $names . -}}{{- end -}}
  {{- end -}}
  {{- range .es.targets -}}
    {{- if not (or (has . $names) (has (regexQuoteMeta .) $names)) -}}
      {{- $names = append $names (regexQuoteMeta .) -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $own $key (join "," (uniq $names)) -}}
{{- end -}}
{{- toJson $own -}}
{{- end }}

{{/*
Fail on a null value of a ConfigMap or Secret data map, naming <path>.<key>.
Single home of the null check shared by renderConfigMapData and renderSecretData
(issue #166): both data maps hold strings only, and a null is a value nobody
wrote — "<nil>" in a ConfigMap, the base64 of "null" in a Secret. Renders
nothing when the value is set.
Usage: {{- include "global-chart.rejectNullDataValue" (dict "value" $value "errCtx" $errCtx "key" $key "kind" "Secret") -}}
*/}}
{{- define "global-chart.rejectNullDataValue" -}}
{{- if kindIs "invalid" .value -}}
{{- fail (printf "%s.%s: a null value reached a %s, which holds strings only. Set a value — \"\" for an empty string — or remove the key." .errCtx .key .kind) -}}
{{- end -}}
{{- end }}

{{/*
Render the body of a ConfigMap "data:" block: one "key: value" line per entry, at
indent 0. The caller owns the "data:" key and applies its own nindent 2.
Usage: {{- include "global-chart.renderConfigMapData" (dict "data" $deploy.configMap "deploymentName" $name) | nindent 2 }}
Map/slice values are serialized with toYaml into a block scalar, everything else
printed through printScalar and quoted — a bare toString turned 10000000 into
"1e+07" (issue #132). A null value fails, naming
workloads.<deploymentName>.configMap.<key>, before it reaches printScalar,
whose own null message cannot name the key:
ConfigMap.data is map[string]string, so every value has to render as a YAML
string or the API server rejects the manifest.
Keys are quoted, here and in renderSecretData: a bare `on`, `0x1F` or `1.10` is
reparsed as a YAML 1.1 scalar and reaches the API server as "true", "31", "1.1"
(issue #152).
Returns empty string on an empty map; callers guard on the map being non-empty.
Built by joining lines rather than by literal text + whitespace control, unlike the
block helpers above: those own their block key and so start on literal text, while a
body-only helper written as a literal range emits a leading newline, which the
caller's nindent turns into a line of bare spaces.
*/}}
{{- define "global-chart.renderConfigMapData" -}}
{{- $errCtx := printf "%s.configMap" (include "global-chart.deploymentValuesPath" .deploymentName) -}}
{{- $lines := list -}}
{{- range $key, $value := .data -}}
{{- include "global-chart.rejectNullDataValue" (dict "value" $value "errCtx" $errCtx "key" $key "kind" "ConfigMap") -}}
{{- if or (kindIs "map" $value) (kindIs "slice" $value) -}}
{{- $lines = append $lines (printf "%s: |-\n%s" ($key | quote) (toYaml $value | indent 2)) -}}
{{- else -}}
{{- $lines = append $lines (printf "%s: %s" ($key | quote) (include "global-chart.printScalar" $value | quote)) -}}
{{- end -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- end }}

{{/*
Render the body of a Secret "data:" block: one "key: <base64>" line per entry, at
indent 0. The caller owns the "data:" key and applies its own nindent 2.
Usage: {{- include "global-chart.renderSecretData" (dict "data" $deploy.secret "deploymentName" $name) | nindent 2 }}
Strings are base64-encoded as-is, everything else through toYaml first. A null
fails, naming workloads.<deploymentName>.secret.<key>: toYaml nil is the
string "null", and the app would read those four characters as its secret
(issue #166). renderConfigMapData fails on a null the same way.
Returns empty string on an empty map; callers guard on the map being non-empty.
*/}}
{{- define "global-chart.renderSecretData" -}}
{{- $errCtx := printf "%s.secret" (include "global-chart.deploymentValuesPath" .deploymentName) -}}
{{- $lines := list -}}
{{- range $key, $value := .data -}}
{{- include "global-chart.rejectNullDataValue" (dict "value" $value "errCtx" $errCtx "key" $key "kind" "Secret") -}}
{{- if kindIs "string" $value -}}
{{- $lines = append $lines (printf "%s: %s" ($key | quote) ($value | b64enc | quote)) -}}
{{- else -}}
{{- $lines = append $lines (printf "%s: %s" ($key | quote) (toYaml $value | b64enc | quote)) -}}
{{- end -}}
{{- end -}}
{{- join "\n" $lines -}}
{{- end }}

{{/*
Render the "rules:" block of a Role, at indent 0: the rbacs.roles entry's rules,
or [] when it has none. Single home for the real Role and its hook-prerequisite
copy (ADR 0010), so the copy cannot grant something the real Role does not.
Usage: {{ include "global-chart.renderRoleRules" $role.rules }}
*/}}
{{- define "global-chart.renderRoleRules" -}}
rules:
{{- with include "global-chart.passthroughYaml" . }}
{{ . | indent 2 }}
{{- else }}
  []
{{- end }}
{{- end }}

{{/*
The parentRefs of a route as NOTES.txt lists them, one "  - <name> (namespace:
…) (listener: …)" line each, every line led by a newline. Shared by the HTTP
and the L4 routes, so the two lists read alike. A null item is skipped: the
route template reports it.
Usage: {{- include "global-chart.parentRefNotes" $route.parentRefs }}
*/}}
{{- define "global-chart.parentRefNotes" -}}
{{- range . }}
{{- $ref := default (dict) . }}
  - {{ $ref.name }}{{ if $ref.namespace }} (namespace: {{ $ref.namespace }}){{ end }}{{ if $ref.sectionName }} (listener: {{ $ref.sectionName }}){{ end }}
{{- end }}
{{- end }}

{{/*
The HTTPRoutes the release renders (issues #195, #196), as a JSON list of
{errCtx, name, route, single}: the single httpRoute when enabled, then one per
httpRoutes entry, both named by gatewayRouteName. errCtx is the values path of
the route, single tells the shorthand from a map entry. The single home of
that list, read by
httproute.yaml, securitypolicy.yaml, validateNameCollisions and NOTES.txt.
Usage: {{- range (include "global-chart.httpRouteEntries" . | fromJsonArray) }}
Routes come back through JSON, so their numbers are float64: see the file
header.
*/}}
{{- define "global-chart.httpRouteEntries" -}}
{{- $entries := list -}}
{{- $single := default (dict) .Values.httpRoute -}}
{{- if $single.enabled -}}
  {{- $entries = append $entries (dict "errCtx" "httpRoute" "name" (include "global-chart.gatewayRouteName" (dict "root" .)) "route" $single "single" true) -}}
{{- end -}}
{{- range $key, $route := (default (dict) .Values.httpRoutes) -}}
  {{- /* A null entry is unset, like a null workloads entry: no route */ -}}
  {{- if not (kindIs "invalid" $route) -}}
  {{- $entries = append $entries (dict "errCtx" (printf "httpRoutes.%s" $key) "name" (include "global-chart.gatewayRouteName" (dict "root" $ "key" $key)) "route" (default (dict) $route) "single" false) -}}
  {{- end -}}
{{- end -}}
{{- $entries | toJson -}}
{{- end }}

{{/*
The L4 route kinds (issue #194), as a JSON list of {kind, field, protocol}: the
values map each kind is declared in, and the protocol its backends must carry.
The single home of that enumeration, read by l4routes.yaml, the collision
check in validateNameCollisions and NOTES.txt: a new kind (TLSRoute) is one
row here, not three edits that can drift.
Usage: {{- range (include "global-chart.l4RouteKinds" . | fromJsonArray) }}
*/}}
{{- define "global-chart.l4RouteKinds" -}}
{{- list
      (dict "kind" "TCPRoute" "field" "tcpRoutes" "protocol" "TCP")
      (dict "kind" "UDPRoute" "field" "udpRoutes" "protocol" "UDP")
    | toJson -}}
{{- end }}

{{/*
Resolve a backend reference to a {name, port} dict, emitted as JSON for the caller to parse via fromJson.
Usage:
  {{- $b := include "global-chart.resolveBackend" (dict "root" $root "ref" $hostEntry "errCtx" (printf "ingress.hosts[%d]" $hostIdx) "protocol" "TCP") | fromJson -}}
  {{- $svcName := $b.name -}}
  {{- $svcPort := $b.port -}}

Inputs (dict):
  - root        (required) — Helm root context (the chart "." passed in)
  - ref         (required) — host entry (ingress) or backendRef (httpRoute, tcpRoutes, udpRoutes) map;
                             supports .service.name/.port, and .workload with an optional .portName
  - errCtx      (required) — values path of ref (ingress.hosts[<i>], httpRoute.rules[<i>].backendRefs[<j>]);
                             leads every fail message, "<values path>: <problem>" (issue #190).
  - protocol    (required) — the protocol the consumer forwards: "TCP" for ingress, httpRoute and
                             tcpRoutes, "UDP" for udpRoutes.

Resolution priority (mirrors the historical inline ingress logic):
  1. Explicit service override: ref.service.name set      → {name=ref.service.name, port=ref.service.port|80}
  2. Workload reference:        ref.workload set          → {name=deploymentFullname, port=the Service port named
                                                             ref.portName, or the primary port}
                                with validations: workload exists, enabled, service.enabled != false
  3. Otherwise: fail with actionable message.

portName (issue #194) names a port of the workload's Service — the primary
port's name (servicePrimaryPort, "http" by default) or an extraPorts[].name —
and resolves to its number, since a Gateway API backendRef carries numbers only.
It is the single home of picking a workload's port, so ingress, httpRoute and
the L4 routes all get it. Rejected alongside a service carrying a name or a
port (a foreign Service carries its own port) and on a name the Service lacks.
A null portName or service.port is unset, as the key left out (issue #303).
The port picked, primary included, must carry the consumer's protocol:
Kubernetes accepts a TCP route to a UDP port, and the traffic never arrives. A service backend is not checked:
the chart does not know a foreign Service's ports.

Output: JSON string of the form {"name":"<svc>","port":<int>}
Numbers come back float64: see the file header.
*/}}
{{- define "global-chart.resolveBackend" -}}
{{- $root := .root -}}
{{- $ref := .ref -}}
{{- $path := required "resolveBackend: errCtx is required (the values path of ref)" .errCtx -}}
{{- $protocol := required "resolveBackend: protocol is required (the protocol the consumer forwards)" .protocol -}}
{{- $svcName := "" -}}
{{- $svcPort := 80 -}}
{{- $hasPortName := eq (include "global-chart.isSet" (list $ref "portName")) "true" -}}
{{- if $hasPortName -}}
  {{- /* service: {name: ""} is the absent service of priority 1 below (the
         ingress default host carries it), so it does not conflict; a name or
         a port does: either one says which port to reach, and so does portName */ -}}
  {{- if and $ref.service (or $ref.service.name (eq (include "global-chart.isSet" (list $ref.service "port")) "true")) -}}
    {{- fail (printf "%s.portName: set together with service. portName picks a port of a workload's Service; a service backend carries its own port. Drop one of them." $path) -}}
  {{- end -}}
{{- end -}}

{{- /* Priority 1: Explicit service override.
       This 80 is deliberately NOT servicePrimaryPort's: ref.service is an
       arbitrary Service in the cluster, with only name/port — no portName, no
       targetPort. Its default merely coincides with the chart's primary port;
       sharing a home would couple a workload's primary port to a foreign
       Service's. */ -}}
{{- if and (hasKey $ref "service") $ref.service $ref.service.name -}}
  {{- $svcName = $ref.service.name -}}
  {{- $svcPort = ternary $ref.service.port 80 (eq (include "global-chart.isSet" (list $ref.service "port")) "true") -}}
{{- /* Priority 2: workload reference */ -}}
{{- else if $ref.workload -}}
  {{- $depName := $ref.workload -}}
  {{- include "global-chart.requireWorkloadEntry" (dict "root" $root "name" $depName "errCtx" (printf "%s.workload" $path)) -}}
  {{- $deploy := index $root.Values.workloads $depName -}}
  {{- if ne (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- fail (printf "%s.workload: references workload '%s', which has enabled: false (its Service will not be created)" $path $depName) -}}
  {{- end -}}
  {{- $depSvc := default (dict) $deploy.service -}}
  {{- if ne (include "global-chart.serviceEnabled" $depSvc) "true" -}}
    {{- fail (printf "%s.workload: references workload '%s', which has service.enabled: false. Enable the service or remove the reference." $path $depName) -}}
  {{- end -}}
  {{- $svcName = include "global-chart.deploymentFullname" (dict "root" $root "deploymentName" $depName) -}}
  {{- $svcPorts := include "global-chart.servicePorts" (dict "service" $depSvc) | fromJsonArray -}}
  {{- $ports := dict -}}
  {{- range $svcPorts -}}
    {{- $_ := set $ports .name . -}}
  {{- end -}}
  {{- $portName := ternary $ref.portName (first $svcPorts).name $hasPortName -}}
  {{- if not (hasKey $ports $portName) -}}
    {{- fail (printf "%s.portName: '%s' names no port of the Service of workload '%s' (ports: %s). Use the name of service.portName or of a service.extraPorts entry." $path $portName $depName (keys $ports | sortAlpha | join ", ")) -}}
  {{- end -}}
  {{- $picked := index $ports $portName -}}
  {{- if ne $picked.protocol $protocol -}}
    {{- /* The path is the key that picked the port: portName when set, the
           backend itself when it fell back on the primary port */ -}}
    {{- $protoCtx := ternary (printf "%s.portName" $path) $path $hasPortName -}}
    {{- fail (printf "%s: resolves to the %s port '%s' of workload '%s', but this backend forwards %s. Kubernetes accepts the route and the traffic never arrives. Pick a %s port with portName." $protoCtx $picked.protocol $portName $depName $protocol $protocol) -}}
  {{- end -}}
  {{- $svcPort = $picked.port -}}
{{- /* Priority 3: Error - must specify workload or service */ -}}
{{- else -}}
  {{- fail (printf "%s: must specify either 'workload' (name of a workload) or 'service.name' (explicit service name)" $path) -}}
{{- end -}}

{{- dict "name" $svcName "port" $svcPort | toJson -}}
{{- end }}

{{/*
Render an ExternalSecret remoteRef block, shared by both the data-list and
single-key branches of externalsecret.yaml so their defaults can never drift.
`property` and `version` carry no chart-side default — ESO defaults them at the
CRD level — so they are emitted only when the key is present, keyed on `hasKey`
rather than truthiness: an explicit empty string is the user's input and is
passed through, not silently dropped. `version` goes through `quote` because the
schema accepts a number for it (`version: 3`) while the CRD wants a string;
printScalar first, so a large number does not become "1e+07".
Usage: {{- include "global-chart.renderExternalSecretRemoteRef" (dict "remote" $remote "errCtx" (printf "externalSecrets.%s.remote" $name)) | nindent 8 }}
Inputs (dict):
  - remote    (required) — the remote map (key + optional conversion/decoding/metadata strategies, property, version)
  - errCtx    (required) — values path of the remote map; leads the message when remote.key is missing
*/}}
{{- define "global-chart.renderExternalSecretRemoteRef" -}}
{{- $remote := .remote -}}
conversionStrategy: {{ ternary $remote.conversionStrategy "Default" (eq (include "global-chart.isSet" (list $remote "conversionStrategy")) "true") | quote }}
decodingStrategy: {{ ternary $remote.decodingStrategy "None" (eq (include "global-chart.isSet" (list $remote "decodingStrategy")) "true") | quote }}
key: {{ required (printf "%s.key: mandatory" (required "renderExternalSecretRemoteRef: errCtx is required (the values path of the remote)" .errCtx)) $remote.key | quote }}
metadataPolicy: {{ ternary $remote.metadataPolicy "None" (eq (include "global-chart.isSet" (list $remote "metadataPolicy")) "true") | quote }}
{{- if eq (include "global-chart.isSet" (list $remote "property")) "true" }}
property: {{ $remote.property | quote }}
{{- end }}
{{- if hasKey $remote "version" }}
version: {{ include "global-chart.printScalar" (dict "value" $remote.version "errCtx" (printf "%s.version" .errCtx)) | quote }}
{{- end }}
{{- end }}

{{/*
Container ports for a workload's pod spec, derived from its Services: `service`,
then each extraServices entry in key order (issue #381).
Single source of truth for the pod side of the Services: workload.yaml renders
this list, and validateServiceTargetPorts checks named targetPorts against it,
so the two can never drift — that drift is what made service.targetPort unusable
(issue #82).

The Service's targetPort decides the pod's port: a number IS the port, a name has
to resolve to one of these entries. Every numeric targetPort under extraPorts or
extraServices.<key>.ports is therefore declared here as well, named after its Service port, so that a named
targetPort has something to bind to.

Entries are deduplicated by name and by number+protocol. A numeric targetPort
reaches a pod port whether or not the container declares it, so re-declaring an
already-declared port would buy nothing and risk a duplicate name, which the API
server rejects. The protocol is part of the key because the same number under
two protocols is a distinct port — TCP and UDP on 53 is the ordinary DNS shape.
The primary port is declared with service.enabled false too, so an extra Service
may target it by name. That is why this walks `service` and `extraServices`
itself rather than through workloadServices, which leaves a disabled primary
Service out, and builds the Services' names, for which it needs the release.
Usage: {{ include "global-chart.containerPorts" $deploy | fromJsonArray }}
Input: the workload.
Numbers come back float64: see the file header.
*/}}
{{- define "global-chart.containerPorts" -}}
{{- $svc := default (dict) .service -}}
{{- $primary := include "global-chart.servicePrimaryPort" (dict "service" $svc) | fromJson -}}
{{- $portName := $primary.name -}}
{{- $targetPort := $primary.targetPort -}}
{{- $containerPort := kindIs "string" $targetPort | ternary $primary.port $targetPort -}}
{{- $protocol := $primary.protocol -}}
{{- $ports := list (dict "name" $portName "containerPort" $containerPort "protocol" $protocol) -}}
{{- $names := dict $portName true -}}
{{- $numbers := dict (printf "%s/%s" (include "global-chart.printScalar" $containerPort) $protocol) true -}}
{{- $extraPorts := default (list) $svc.extraPorts -}}
{{- range $extra := .extraServices -}}
  {{- $extraPorts = concat $extraPorts (default (list) (default (dict) $extra).ports) -}}
{{- end -}}
{{- range $extraPorts -}}
  {{- if and (kindIs "map" .) (not (kindIs "string" .targetPort)) -}}
    {{- $extraProtocol := include "global-chart.extraPortProtocol" . -}}
    {{- $key := printf "%s/%s" (include "global-chart.printScalar" .targetPort) $extraProtocol -}}
    {{- if and (not (hasKey $names .name)) (not (hasKey $numbers $key)) -}}
      {{- $ports = append $ports (dict "name" .name "containerPort" .targetPort "protocol" $extraProtocol) -}}
      {{- $_ := set $names .name true -}}
      {{- $_ := set $numbers $key true -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $ports | toJson -}}
{{- end }}

{{/*
The primary port of a workload's Service: the single home of its four
defaults (`port` 80, `name` "http", `protocol` TCP, `targetPort` following the
name). Read by service.yaml, containerPorts, servicePorts (and through it by
validateServicePorts and resolveBackend) and the connection test: every place
that used to carry its own copy of one of them.

The default targetPort follows the port's name, not the literal "http": with a
custom portName and no targetPort, "http" would name a port nothing declares.

Only the primary port is here. extraPorts entries have name/port/targetPort all
required by the schema, and by validateNullItems on a null (nullItemFields);
their one default, the protocol, lives in extraPortProtocol.
A null key is unset, as the key left out: it takes its default (issue #303).
Usage: {{ $primary := include "global-chart.servicePrimaryPort" (dict "service" $svc) | fromJson }}
Input: the workload's service map, already defaulted to (dict) by the caller.
Output: JSON of the form {"port":80,"name":"http","protocol":"TCP","targetPort":"http"}
Numbers come back float64: see the file header.
*/}}
{{- define "global-chart.servicePrimaryPort" -}}
{{- $svc := .service -}}
{{- $name := ternary $svc.portName "http" (eq (include "global-chart.isSet" (list $svc "portName")) "true") -}}
{{- dict
      "port" (ternary $svc.port 80 (eq (include "global-chart.isSet" (list $svc "port")) "true"))
      "name" $name
      "protocol" (ternary $svc.protocol "TCP" (eq (include "global-chart.isSet" (list $svc "protocol")) "true") | upper)
      "targetPort" (ternary $svc.targetPort $name (eq (include "global-chart.isSet" (list $svc "targetPort")) "true"))
    | toJson -}}
{{- end }}

{{/*
The Services a workload renders for its clients, as a JSON list: the primary
one unless service.enabled is false, then each extraServices entry that is not
empty, in key order (issue #381). The single home of that enumeration, read by
service.yaml, NOTES.txt, validateFullname, validateNameCollisions,
validateServiceTargetPorts and validateServicePorts. containerPorts is the one
reader of extraServices that walks it itself: it declares the primary port of a
disabled Service too (its header). A StatefulSet's headless Service is listed,
last, only with withHeadless, which service.yaml passes: it is the workload's
own plumbing, with none of the fields a client-facing Service takes (ADR 0020).
The caller tests deploymentEnabled.
Each entry: name (rendered) · path (its key under the workload: "service",
"extraServices.<key>") · primary · portsKey (the list its declared ports sit
in: "extraPorts", "ports") · spec (its values map) · generatedName (false when
the entry fixes its own name) · headless (true, on the headless one only, which
has no path or generatedName).
Usage: {{- range (include "global-chart.workloadServices" (dict "root" $root "deploymentName" $name "deploy" $deploy) | fromJsonArray) }}
Numbers come back float64: see the file header.
*/}}
{{- define "global-chart.workloadServices" -}}
{{- $args := . -}}
{{- $out := list -}}
{{- $svc := default (dict) .deploy.service -}}
{{- if eq (include "global-chart.serviceEnabled" $svc) "true" -}}
  {{- $out = append $out (dict "name" (include "global-chart.deploymentFullname" .) "path" "service" "primary" true "portsKey" "extraPorts" "spec" $svc "generatedName" true) -}}
{{- end -}}
{{- range $key, $extra := .deploy.extraServices -}}
  {{- if include "global-chart.isNonEmptyEntry" $extra -}}
    {{- $path := printf "extraServices.%s" $key -}}
    {{- $_ := required (printf "%s.%s.ports: mandatory, with at least one port" (include "global-chart.deploymentValuesPath" $args.deploymentName) $path) ($extra.ports | default "") -}}
    {{- $name := include "global-chart.extraServiceName" (dict "root" $args.root "deploymentName" $args.deploymentName "key" $key "service" $extra) -}}
    {{- $out = append $out (dict "name" $name "path" $path "primary" false "portsKey" "ports" "spec" $extra "generatedName" (empty $extra.name)) -}}
  {{- end -}}
{{- end -}}
{{- if and .withHeadless (include "global-chart.isStatefulSet" .deploy) -}}
  {{- $out = append $out (dict "name" (include "global-chart.headlessServiceName" .) "primary" true "portsKey" "extraPorts" "spec" $svc "headless" true) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end }}

{{/*
Every port of a Service of a workload, in the order service.yaml renders them:
the primary port first (from servicePrimaryPort), then each extraPorts entry
with its protocol from extraPortProtocol. An extra Service (issue #381) has no
primary port: its `ports` entries only. The single home of that enumeration
on the Service side, read by validateServicePorts and resolveBackend; the pod
side, which deduplicates, is containerPorts.
Usage: {{ $ports := include "global-chart.servicePorts" (dict "service" $svc) | fromJsonArray }}
       {{ $ports := include "global-chart.servicePorts" (dict "extraService" $extra) | fromJsonArray }}
Input: `service` as servicePrimaryPort, or `extraService`, an extraServices entry.
Output: JSON list of {"name","port","protocol","index"}; index is the
position in extraPorts or ports, -1 for the primary port. Numbers come back float64: see
the file header.
*/}}
{{- define "global-chart.servicePorts" -}}
{{- $ports := list -}}
{{- $entries := (default (dict) .extraService).ports -}}
{{- if hasKey . "service" -}}
  {{- $primary := include "global-chart.servicePrimaryPort" . | fromJson -}}
  {{- $ports = list (dict "name" $primary.name "port" $primary.port "protocol" $primary.protocol "index" -1) -}}
  {{- $entries = .service.extraPorts -}}
{{- end -}}
{{- range $i, $port := (default (list) $entries) -}}
  {{- /* A null item is validateNullItems' to report */ -}}
  {{- if kindIs "map" $port -}}
  {{- $ports = append $ports (dict "name" $port.name "port" $port.port "protocol" (include "global-chart.extraPortProtocol" $port) "index" $i) -}}
  {{- end -}}
{{- end -}}
{{- $ports | toJson -}}
{{- end }}

{{/*
The protocol of a service.extraPorts or extraServices.<key>.ports entry: its
own, uppercased, or TCP. The one home of that default, read by service.yaml,
containerPorts and servicePorts.
Usage: {{ include "global-chart.extraPortProtocol" $extraPort }}
*/}}
{{- define "global-chart.extraPortProtocol" -}}
{{- default "TCP" .protocol | upper -}}
{{- end }}

{{/*
The type of a workload's Service, primary or extra: its own, or ClusterIP. The
one home of that default, read by service.yaml and validateServicePorts.
Usage: {{ include "global-chart.serviceType" $svc }}
Input: the service map or extraServices entry, already defaulted to (dict) by the caller.
*/}}
{{- define "global-chart.serviceType" -}}
{{- ternary .type "ClusterIP" (eq (include "global-chart.isSet" (list . "type")) "true") -}}
{{- end }}

{{/*
The spec body of a release secret store (ADR 0025), at indent 0: GCP Secret
Manager on Workload Identity, the only provider and auth the schema admits.
serviceAccountRef is written from saName, never read from values: the schema
rejects it there, so the store cannot name another ServiceAccount than the
one declared. Single home of the body for the store and, with #362, its hook
prerequisite copy, which passes its own saName (ADR 0005). A field empty or
null is left out, as ESO's CRD makes each optional.
Params:
  store  - the secretStores entry
  saName - the ServiceAccount the store authenticates as
*/}}
{{- define "global-chart.renderSecretStoreSpec" -}}
{{- $gcpsm := default (dict) (default (dict) .store.provider).gcpsm -}}
{{- $wi := default (dict) (default (dict) $gcpsm.auth).workloadIdentity -}}
{{- $wiOut := dict "serviceAccountRef" (dict "name" (required "renderSecretStoreSpec: saName is required" .saName)) -}}
{{- range $f := list "clusterLocation" "clusterName" "clusterProjectID" -}}
{{- with index $wi $f -}}{{- $_ := set $wiOut $f . -}}{{- end -}}
{{- end -}}
{{- $out := dict "auth" (dict "workloadIdentity" $wiOut) -}}
{{- range $f := list "projectID" "location" "secretVersionSelectionPolicy" -}}
{{- with index $gcpsm $f -}}{{- $_ := set $out $f . -}}{{- end -}}
{{- end -}}
{{- toYaml (dict "provider" (dict "gcpsm" $out)) -}}
{{- end }}

{{/*
Whether a store reference ({kind, name}) names a release secret store (ADR
0025): kind SecretStore, or unset, which ESO defaults to SecretStore, and a
name that is a key of secretStores holding an entry. The one match by which
the chart recognises its own store, for the store copy's consumers
(externalSecretReleaseStores) and the ExternalSecret copy that names the
store copy (renderExternalSecretSpec) alike. Returns "true" or "".
Params: root · ref.
*/}}
{{- define "global-chart.isReleaseSecretStoreRef" -}}
{{- $ref := default (dict) .ref -}}
{{- if and (eq (toString (default "SecretStore" $ref.kind)) "SecretStore") $ref.name -}}
{{- include "global-chart.isNonEmptyEntry" (index (default (dict) .root.Values.secretStores) (toString $ref.name)) -}}
{{- end -}}
{{- end }}

{{/*
The release secret stores an externalSecrets entry reads (ADR 0025): the
spec-level secretstore and every dataFrom[].sourceRef.storeRef that
isReleaseSecretStoreRef matches, each once. JSON list of store keys.
Params: root · secret (the externalSecrets entry, may be nil).
Usage: {{ include "global-chart.externalSecretReleaseStores" (dict "root" $root "secret" $secret) | fromJsonArray }}
*/}}
{{- define "global-chart.externalSecretReleaseStores" -}}
{{- $root := .root -}}
{{- $secret := default (dict) .secret -}}
{{- $refs := list $secret.secretstore -}}
{{- range $item := (default (list) $secret.dataFrom) -}}
{{- $refs = append $refs (default (dict) (default (dict) $item).sourceRef).storeRef -}}
{{- end -}}
{{- $out := list -}}
{{- range $ref := $refs -}}
{{- if include "global-chart.isReleaseSecretStoreRef" (dict "root" $root "ref" $ref) -}}
{{- $out = append $out (toString $ref.name) -}}
{{- end -}}
{{- end -}}
{{- $out | uniq | toJson -}}
{{- end }}

{{/*
The spec body of an ExternalSecret, at indent 0, with the validation of its
values. Single home for the real ExternalSecret and its hook-prerequisite copy
(ADR 0007): a copy that re-derived the body inline would diverge in silence,
for the reason ADR 0005 gives for the ConfigMap/Secret copies.
Knows nothing about hooks: the copy's three differences arrive as overrides.
Params:
  root, key, secret - the chart context, the externalSecrets key and its map
  targetName        - optional; overrides target.name (the copy's own Secret)
  creationPolicy    - optional; overrides target.creationPolicy (the copy's Owner)
  storeCopies       - optional; true names, in every store reference that
                      isReleaseSecretStoreRef matches, the store's copy
                      (secretStoreHookName) instead (ADR 0025)
*/}}
{{- define "global-chart.renderExternalSecretSpec" -}}
{{- $key := .key -}}
{{- $secret := .secret -}}
{{- include "global-chart.rejectNullItems" (dict "list" $secret.data "errCtx" (printf "externalSecrets.%s.data" $key)) -}}
{{- include "global-chart.rejectNullItems" (dict "list" $secret.dataFrom "errCtx" (printf "externalSecrets.%s.dataFrom" $key)) -}}
{{- $target := default (dict) $secret.target -}}
{{- /* A null form key is unset, as the key left out (issue #304) */ -}}
{{- $hasData := eq (include "global-chart.isSet" (list $secret "data")) "true" -}}
{{- $hasDataFrom := eq (include "global-chart.isSet" (list $secret "dataFrom")) "true" -}}
{{- $hasSingleKey := or (eq (include "global-chart.isSet" (list $secret "remote")) "true") (eq (include "global-chart.isSet" (list $secret "secretkey")) "true") -}}
{{- if and (or $hasData $hasDataFrom) $hasSingleKey -}}
{{- fail (printf "externalSecrets.%s: single-key form ('remote'/'secretkey') cannot be combined with 'data' or 'dataFrom'" $key) -}}
{{- end -}}
{{/* A dataFrom whose every entry carries its own sourceRef (generatorRef or
     per-item storeRef) needs no spec-level store: the CRD makes secretStoreRef
     optional. An empty list is not self-contained — it would render a
     store-less, data-less ExternalSecret. A ref set without the keys the
     schema requires, {} or nulls only, or with one of them "", fails naming
     the key (issue #309): dataFrom is a passthrough surface, so a ref its
     nulls empty stays, as {}, and ESO's CRD rejects a ref to no store or
     generator at apply. $sourceRefRequired mirrors the
     schema's sourceRef, held to it by lint-templates' sourceref-required. */}}
{{- $sourceRefRequired := dict "generatorRef" (list "kind" "name") "storeRef" (list "name") -}}
{{- $selfContainedDataFrom := and $hasDataFrom (not $hasData) (gt (len (default (list) $secret.dataFrom)) 0) -}}
{{- range $i, $item := $secret.dataFrom -}}
{{- $sourceRef := default (dict) $item.sourceRef -}}
{{- $hasRef := false -}}
{{- range $ref, $requiredKeys := $sourceRefRequired -}}
{{- if eq (include "global-chart.isSet" (list $sourceRef $ref)) "true" -}}
{{- $hasRef = true -}}
{{- range $requiredKeys -}}
{{- $refMap := index $sourceRef $ref -}}
{{- if or (ne (include "global-chart.isSet" (list $refMap .)) "true") (empty (index $refMap .)) -}}
{{- fail (printf "externalSecrets.%s.dataFrom[%d].sourceRef.%s.%s: mandatory" $key $i $ref .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $hasRef -}}
{{- $selfContainedDataFrom = false -}}
{{- end -}}
{{- end -}}
{{- $secretStore := $secret.secretstore -}}
{{- if not $selfContainedDataFrom -}}
{{- $secretStore = required (printf "externalSecrets.%s.secretstore: mandatory unless every dataFrom entry carries its own sourceRef (generatorRef or storeRef)" $key) $secret.secretstore -}}
{{- end -}}
{{- if or $hasData $hasDataFrom }}
{{- if $hasData }}
data:
  {{- range $i, $item := $secret.data }}
  {{- $itemRemote := required (printf "externalSecrets.%s.data[%d].remote: mandatory" $key $i) $item.remote }}
  - remoteRef:
      {{- include "global-chart.renderExternalSecretRemoteRef" (dict "remote" $itemRemote "errCtx" (printf "externalSecrets.%s.data[%d].remote" $key $i)) | nindent 6 }}
    secretKey: {{ required (printf "externalSecrets.%s.data[%d].secretkey: mandatory" $key $i) $item.secretkey | quote }}
  {{- end }}
{{- end }}
{{- if $hasDataFrom }}
{{- $dataFrom := $secret.dataFrom }}
{{- if .storeCopies }}
{{- $dataFrom = deepCopy $secret.dataFrom }}
{{- range $item := $dataFrom }}
{{- $storeRef := (default (dict) $item.sourceRef).storeRef }}
{{- if include "global-chart.isReleaseSecretStoreRef" (dict "root" $.root "ref" $storeRef) }}
{{- $_ := set $storeRef "name" (include "global-chart.secretStoreHookName" (toString $storeRef.name)) }}
{{- end }}
{{- end }}
{{- end }}
dataFrom:
  {{- include "global-chart.toYamlWithoutNulls" $dataFrom | nindent 2 }}
{{- end }}
{{- else }}
{{- $remote := required (printf "externalSecrets.%s.remote: mandatory" $key) $secret.remote }}
data:
  - remoteRef:
      {{- include "global-chart.renderExternalSecretRemoteRef" (dict "remote" $remote "errCtx" (printf "externalSecrets.%s.remote" $key)) | nindent 6 }}
    secretKey: {{ required (printf "externalSecrets.%s.secretkey: mandatory" $key) $secret.secretkey | quote }}
{{- end }}
refreshInterval: {{ ternary $secret.refreshInterval "1h" (eq (include "global-chart.isSet" (list $secret "refreshInterval")) "true") | quote }}
{{- /* Emitted whenever a store is required — so an incomplete secretstore
       still fails on the store-backed path — and also when a self-contained
       dataFrom supplies one anyway: ESO lets a per-item sourceRef override a
       spec-level store. A self-contained dataFrom with an empty secretstore
       is the one case that renders neither: nothing to emit, nothing needed. */}}
{{- if or (not $selfContainedDataFrom) $secretStore }}
secretStoreRef:
  kind: {{ required (printf "externalSecrets.%s.secretstore.kind: mandatory" $key) $secretStore.kind | quote }}
  {{- $storeName := required (printf "externalSecrets.%s.secretstore.name: mandatory" $key) $secretStore.name }}
  {{- if and .storeCopies (include "global-chart.isReleaseSecretStoreRef" (dict "root" .root "ref" $secretStore)) }}
  {{- $storeName = include "global-chart.secretStoreHookName" (toString $storeName) }}
  {{- end }}
  name: {{ $storeName | quote }}
{{- end }}
target:
  creationPolicy: {{ default (include "global-chart.externalSecretCreationPolicy" $secret) .creationPolicy | quote }}
  deletionPolicy: {{ ternary $target.deletionPolicy "Retain" (eq (include "global-chart.isSet" (list $target "deletionPolicy")) "true") | quote }}
  name: {{ default (include "global-chart.externalSecretTargetName" .) .targetName | quote }}
  {{- if eq (include "global-chart.isSet" (list $target "immutable")) "true" }}
  immutable: {{ $target.immutable }}
  {{- end }}
  {{- with include "global-chart.passthroughYaml" $target.template }}
  template:
    {{- . | nindent 4 }}
  {{- end }}
{{- end }}

{{/*
Resolve a list of externalSecrets references ({name, mountPath?}) to what a pod
consumes, split by form: `env` holds the Secret names to inject as envFrom
sources, `mounted` the {key, secretName, volumeName, mountPath} of the entries that
carry a mountPath. `specs` holds the real ExternalSecret spec of every entry,
in list order, rendered by renderExternalSecretSpec whatever `hook` says: the
input of the workload's checksum/external-secrets (issue #174), ignored by the
jobs. `targets` holds every Secret name the pod reads, env and mounted, in list
order, each once: the input of the workload's Reloader annotation (ADR 0016).
Returns JSON {env: [...], mounted: [...], specs: [...], targets: [...]}; callers do
`include ... | fromJson` and render `mounted` through
containerVolumeMounts / renderExternalSecretVolumes.
A reference names a key of the root externalSecrets map, never a Secret name:
the generated names are not a public interface (ADR 0007). Fails at render
time, rather than at apply time far from the cause, on a key that names
nothing, on a mounted key that is not a DNS-1123 label, and on a generated
volume name the pod already declares — a volume of `taken` or the same key
mounted twice.
Params:
  root    - chart context
  refs    - the list of references
  hook    - true to read the hook-prerequisite copy's Secret instead of the real one
  taken   - podVolumeNames' map of the volumes the pod declares itself, plus a
            StatefulSet's claim templates: the collision check names their path
  errCtx  - values path of the list's owner, for the fail message
*/}}
{{- define "global-chart.resolveExternalSecretRefs" -}}
{{- $root := .root -}}
{{- $readsCopy := and (hasKey . "hook") .hook -}}
{{- $taken := deepCopy (default (dict) .taken) -}}
{{- $out := dict "env" (list) "mounted" (list) "specs" (list) "targets" (list) -}}
{{- range $i, $ref := (default (list) .refs) -}}
  {{- /* A null ref, or a null name, is validateNullItems' to report */ -}}
  {{- if include "global-chart.isNamedEntry" $ref -}}
  {{- $secret := index (default (dict) $root.Values.externalSecrets) $ref.name -}}
  {{- if not (include "global-chart.isNonEmptyEntry" $secret) -}}
    {{- if hasKey (default (dict) $root.Values.externalSecrets) $ref.name -}}
      {{- fail (printf "%s.externalSecrets: references '%s', which is empty: an empty externalSecrets entry renders no ExternalSecret. Fill the entry, or drop the reference." $.errCtx $ref.name) -}}
    {{- end -}}
    {{- fail (printf "%s.externalSecrets: references '%s', which is not a key of externalSecrets. Name the key of the externalSecrets entry, not the Secret it produces." $.errCtx $ref.name) -}}
  {{- end -}}
  {{- $nameCtx := dict "root" $root "key" $ref.name "secret" $secret -}}
  {{- $_ := set $out "specs" (append $out.specs (include "global-chart.renderExternalSecretSpec" $nameCtx)) -}}
  {{- $secretName := include (ternary "global-chart.externalSecretHookTargetName" "global-chart.externalSecretTargetName" $readsCopy) $nameCtx -}}
  {{- $_ := set $out "targets" (append $out.targets $secretName | uniq) -}}
  {{- if $ref.mountPath -}}
    {{- $volumeName := include "global-chart.externalSecretVolumeName" (dict "key" $ref.name) -}}
    {{- if or (gt (len $volumeName) 63) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $volumeName)) -}}
      {{- fail (printf "externalSecrets.%s: cannot be mounted, its volume name '%s' is not a DNS-1123 label of at most 63 characters. Rename the key, or inject it without a mountPath." $ref.name $volumeName) -}}
    {{- end -}}
    {{- if hasKey $taken $volumeName -}}
      {{- fail (printf "%s.externalSecrets[%d]: the volume '%s' generated for '%s' is already declared by %s. Mount a key once, and do not name your own volumes after it." $.errCtx $i $volumeName $ref.name (index $taken $volumeName)) -}}
    {{- end -}}
    {{- $_ := set $taken $volumeName (printf "%s.externalSecrets[%d]" $.errCtx $i) -}}
    {{- $_ := set $out "mounted" (append $out.mounted (dict "key" $ref.name "secretName" $secretName "volumeName" $volumeName "mountPath" $ref.mountPath)) -}}
  {{- else -}}
    {{- $_ := set $out "env" (append $out.env $secretName) -}}
  {{- end -}}
  {{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The volumeMounts of a pod's main container, in render order, as a JSON list of
volumeMount maps: the user's volumeMounts, the mountedConfigFiles files and
bundles (a workload's only), then the mounted externalSecrets entries, the
inherited before the own. The single home of which mounts land on the
container: workload.yaml and jobPodSpec render this list, and
validateMountPaths checks it for a repeated mountPath (issue #182), so a new
mount source cannot reach the manifest unchecked.
Callers do `include ... | fromJsonArray` and render the result with passthroughYaml.
Params:
  errCtx             - values path of the container's owner (a job's from jobValuesPath)
  volumeMounts       - the container's own volumeMounts, rendered verbatim
  mountedConfigFiles - the workload's mountedConfigFiles (optional)
  inherited          - the resolveExternalSecretRefs `mounted` list a job inherits (optional)
  inheritedCtx       - values path it is inherited from
  externalSecrets    - the container's own resolveExternalSecretRefs `mounted` list
*/}}
{{- define "global-chart.containerVolumeMounts" -}}
{{- $mounts := list -}}
{{- range $i, $m := (default (list) .volumeMounts) -}}
  {{- $mounts = append $mounts (dict "mount" $m "owner" (printf "volumeMounts[%d]" $i)) -}}
{{- end -}}
{{- $mcf := default (dict) .mountedConfigFiles -}}
{{- range $i, $f := (default (list) $mcf.files) -}}
  {{- $path := required (printf "%s.mountedConfigFiles.files[%d].targetPath: required" $.errCtx $i) $f.targetPath -}}
  {{- $mount := dict "name" (include "global-chart.mountedFileVolumeName" (dict "fileName" $f.name)) "mountPath" $path "subPath" (default "" $f.filename) "readOnly" true -}}
  {{- $mounts = append $mounts (dict "mount" $mount "owner" (printf "mountedConfigFiles.files[%d] (%s)" $i $f.name)) -}}
{{- end -}}
{{- range $i, $b := (default (list) $mcf.bundles) -}}
  {{- $path := required (printf "%s.mountedConfigFiles.bundles[%d].mountDir: required" $.errCtx $i) $b.mountDir -}}
  {{- $mount := dict "name" (include "global-chart.mountedBundleVolumeName" (dict "bundleIndex" $i)) "mountPath" $path "readOnly" true -}}
  {{- $mounts = append $mounts (dict "mount" $mount "owner" (printf "mountedConfigFiles.bundles[%d]" $i)) -}}
{{- end -}}
{{- range (default (list) .inherited) -}}
  {{- $mounts = append $mounts (dict "mount" (dict "name" .volumeName "mountPath" .mountPath "readOnly" true) "owner" (printf "externalSecrets '%s' (inherited from %s)" .key $.inheritedCtx)) -}}
{{- end -}}
{{- range (default (list) .externalSecrets) -}}
  {{- $mounts = append $mounts (dict "mount" (dict "name" .volumeName "mountPath" .mountPath "readOnly" true) "owner" (printf "externalSecrets '%s'" .key)) -}}
{{- end -}}
{{- include "global-chart.validateMountPaths" (dict "errCtx" .errCtx "mounts" $mounts) -}}
{{- $out := list -}}
{{- range $mounts -}}{{- $out = append $out .mount -}}{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The volumes of the mounted externalSecrets entries, one per entry of a
resolveExternalSecretRefs `mounted` list, as list items at indent 0. Shared by
workload.yaml and jobPodSpec, so the two render the same Secret volume.
Usage: {{- include "global-chart.renderExternalSecretVolumes" $mounted | nindent 2 }}
*/}}
{{- define "global-chart.renderExternalSecretVolumes" -}}
{{- $out := list -}}
{{- range . -}}
{{- $out = append $out (dict "name" .volumeName "secret" (dict "secretName" .secretName)) -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
The effective creationPolicy of an externalSecrets entry: its own, or Owner.
The ONE place the default is spelled out — renderExternalSecretSpec renders it
and validateNameCollisions decides from it whether the entry owns its target.
Usage: {{ include "global-chart.externalSecretCreationPolicy" $secret }}
*/}}
{{- define "global-chart.externalSecretCreationPolicy" -}}
{{- $target := default (dict) .target -}}
{{- ternary $target.creationPolicy "Owner" (eq (include "global-chart.isSet" (list $target "creationPolicy")) "true") -}}
{{- end -}}

{{/*
Whether an externalSecrets entry rewrites its target: clears the Secret's data
down to its own keys on every refresh, owner or not (Owner, Orphan). Merge and
CreateOrMerge keep the keys they did not write, and None writes nothing. A
rewritten Secret cannot also be one the chart renders (issue #161, ADR 0013);
validateNameCollisions reads this. Returns "true" or "false".
Usage: {{ include "global-chart.externalSecretRewritesTarget" $secret }}
*/}}
{{- define "global-chart.externalSecretRewritesTarget" -}}
{{- has (include "global-chart.externalSecretCreationPolicy" .) (list "Owner" "Orphan") -}}
{{- end -}}

{{/*
The relPath of a mountedConfigFiles bundle file, required (issue #157): the
ConfigMap key (its base) and the projected path both come from it. The one
home of that check, read by mounted-configmap.yaml and workload.yaml: no
validator covers it, so each reader fails with the same message and the
render order does not matter.
Usage: {{ include "global-chart.mountedBundleRelPath" (dict "file" $f "errCtx" $errCtx "bundleIndex" $bi "fileIndex" $fi) }}
*/}}
{{- define "global-chart.mountedBundleRelPath" -}}
{{- required (printf "%s.mountedConfigFiles.bundles[%d].files[%d].relPath: required" .errCtx .bundleIndex .fileIndex) .file.relPath -}}
{{- end }}
