{{/*
Validation helpers for global-chart.

Every fail message a user can cause has one shape: "<values path>: <problem>",
the path being the key that holds the wrong value, as precise as the caller
knows it (issue #190). A job's path comes from jobValuesPath, a workload's
from deploymentValuesPath below: never printf either inline, and pass it to a
helper as errCtx. Two kinds of message keep another shape, each because it
has no path to lead with: a helper's own invariant ("<helper>: …", a chart
bug, not a values one), and a conflict between entries (name collisions, the
fullname). A null read from values fails through
rejectNull (_render-helpers.tpl), naming its key (issue #191). The shape and
its exceptions are mirrored by FAIL_SHAPE in tests/lint-templates.py, which
checks every fail against them: change both.
*/}}

{{/*
The values path of a map entry: "<map path>.<key>", the key alone at the
root (an empty map path). The single home of that join for the walks over
values maps. Read only by checkValueType, rejectNullInLists and
rejectNullItemsAt.
Usage: {{ include "global-chart.childValuesPath" (list $errCtx $key) }}
*/}}
{{- define "global-chart.childValuesPath" -}}
{{- if eq (index . 0) "" -}}{{ index . 1 }}{{- else -}}{{ index . 0 }}.{{ index . 1 }}{{- end -}}
{{- end }}

{{/*
The values path of a workload, "workloads.<name>": its single home, as
jobValuesPath is a job's (and leads a workload-scope job's with it).
Usage: {{ include "global-chart.deploymentValuesPath" $name }}
*/}}
{{- define "global-chart.deploymentValuesPath" -}}
workloads.{{ . }}
{{- end }}

{{/*
Fail on a values node of the wrong type where a template reads into it,
naming its path (issue #235): `<values path>: a number, where the chart reads
a map`. The schema rejects every such node; under --skip-schema-validation a
template that ranges over a number, or reads a field off a list, dies on a raw
Go error naming a template line, and a map given as a list can render in
silence (`envFromConfigMaps: {x: 3}` became a configMapRef named "3").
valuesShape below is the single home of which nodes are read and as what. A
node is in it if and only if its wrong type ends on a raw error or a silent
wrong render: a passthrough node the chart hands to passthroughYaml unread
(tolerations, resources, a container list) stays out, as its wrong type
renders and the API server rejects it. Each node reads exactly the types the
schema accepts there, null aside, or a valid value fails (an imagePullSecrets
item is a map or a string). Called first from validate/validate.yaml, so the
helpers every later check and template reads may take these types for
granted; they stay unguarded. A null is skipped: a null
map value is unset (issue #198), a null list item validateNullItems'.
`make null-sweep-preflight` holds valuesShape to the schema and checks the
nullItemFields and scenario pod-spec-owner contracts. `make null-sweep` runs
that preflight, then gives each map and list node of each scenario the wrong
type: a node in valuesShape must fail
here, one outside it must render or fail naming its path. A silent wrong
render outside it is invisible to any sweep: such a node joins valuesShape by
hand, with a skip-schema/ fixture.
Usage: {{- include "global-chart.validateValueTypes" . -}}
*/}}
{{- define "global-chart.validateValueTypes" -}}
{{- $shape := include "global-chart.valuesShape" . | fromYaml -}}
{{- include "global-chart.checkValueType" (dict "value" .Values "shape" $shape "errCtx" "") -}}
{{- end }}

{{/*
The types the templates read the values as, mirroring the values: a map of
the keys read, `*` standing for every key of a map of named entries; a
one-item list for a list whose items are read, the item its shape; a leaf
naming the types read, `|` between two (an image is a map or a string). A
node under a leaf is not read as a container. The pod-spec owners (a workload,
its hooks and cronjobs, the root ones) mirror podSpecOwners: an owner added
there joins this tree too, or `make null-sweep-preflight` (also run by
`make null-sweep`) fails each one a scenario reaches.
Read only by validateValueTypes.
*/}}
{{- define "global-chart.valuesShape" -}}
global:
  commonAnnotations: map
  commonLabels: map
  imagePullSecrets: [map|string]
workloads:
  "*":
    # the fields a workload shares with its jobs; a job adds env below
    <<: &podSpec
      annotations: map
      dnsConfig: {nameservers: list, searches: list, options: [map]}
      envFromConfigMaps: [string]
      envFromSecrets: [string]
      externalSecrets: [map]
      image: map|string
      imagePullSecrets: [map|string]
      serviceAccount: {annotations: map}
      volumeMounts: [map]
      volumes: [map]
    additionalEnvs: list
    autoscaling: {behavior: map}
    configMap: map
    extraContainers: [{volumeMounts: list}]
    extraInitContainers: [{volumeMounts: list}]
    keda: {annotations: map, triggers: [{authenticationRef: map}]}
    livenessProbe: map
    mountedConfigFiles: {files: [map], bundles: [{files: [map]}]}
    networkPolicy: {policyTypes: list, ingress: list, egress: list}
    pdb: map
    persistentVolumeClaimRetentionPolicy: map
    podAnnotations: map
    podLabels: map
    podRecreation: map
    readinessProbe: map
    reloader: map
    secret: map
    service: {annotations: map, extraPorts: [map], loadBalancerSourceRanges: [string]}
    extraServices: {"*": {annotations: map, loadBalancerSourceRanges: [string], ports: [map]}}
    startupProbe: map
    updateStrategy: {rollingUpdate: map}
    volumeClaimTemplates: [{labels: map}]
    hooks: {"*": {"*": &job {<<: *podSpec, env: list}}}
    cronJobs: {"*": &cronJob {<<: *job, initContainers: [map], podFailurePolicy: {rules: [{onExitCodes: {values: list}}]}}}
hooks: {"*": {"*": *job}}
cronJobs: {"*": *cronJob}
externalSecrets:
  "*":
    annotations: map
    data: [{remote: map}]
    dataFrom: [{sourceRef: {generatorRef: map, storeRef: map}}]
    remote: map
    secretstore: map
    target: map
kedaTriggerAuthentications: {"*": map}
secretStores: {"*": {serviceAccount: {annotations: map}, provider: {gcpsm: {auth: {workloadIdentity: map}}}}}
rbacs: {roles: [{serviceAccount: {annotations: map}}]}
ingress:
  annotations: map
  hosts: [{paths: [map], service: map}]
  tls: [{hosts: list}]
httpRoute: &httpRoute
  basicAuth: map
  jwt: {providers: [map]}
  annotations: map
  hostnames: list
  parentRefs: [map]
  rules: [{backendRefs: [{service: map}], filters: [map]}]
httpRoutes: {"*": *httpRoute}
{{- range (include "global-chart.l4RouteKinds" . | fromJsonArray) }}
{{ .field }}:
  "*":
    annotations: map
    parentRefs: [map]
    rules: [{backendRefs: [{service: map}]}]
{{- end }}
networkPolicies: {"*": {annotations: map, podSelector: map, policyTypes: list, ingress: list, egress: list}}
{{- end }}

{{/*
Check one values node against its shape, then recurse into the entries the
shape names. Read only by validateValueTypes.
*/}}
{{- define "global-chart.checkValueType" -}}
{{- $args := . -}}
{{- if not (kindIs "invalid" .value) -}}
  {{- $want := list "map" -}}
  {{- if kindIs "slice" .shape -}}
    {{- $want = list "list" -}}
  {{- else if kindIs "string" .shape -}}
    {{- $want = splitList "|" .shape -}}
  {{- end -}}
  {{- $got := include "global-chart.valueType" .value -}}
  {{- if not (has $got $want) -}}
    {{- fail (printf "%s: a %s, where the chart reads a %s" .errCtx $got (join " or a " $want)) -}}
  {{- end -}}
  {{- if kindIs "map" .shape -}}
    {{- range $key, $item := $args.value -}}
      {{- $child := ternary (index $args.shape $key) (index $args.shape "*") (hasKey $args.shape $key) -}}
      {{- if $child -}}
        {{- include "global-chart.checkValueType" (dict "value" $item "shape" $child "errCtx" (include "global-chart.childValuesPath" (list $args.errCtx $key))) -}}
      {{- end -}}
    {{- end -}}
  {{- else if kindIs "slice" .shape -}}
    {{- range $i, $item := $args.value -}}
      {{- include "global-chart.checkValueType" (dict "value" $item "shape" (first $args.shape) "errCtx" (printf "%s[%d]" $args.errCtx $i)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
The type of a values node in the words of the values author, not Go's
(`float64`): map, list, string, boolean or number. Read only by
checkValueType.
*/}}
{{- define "global-chart.valueType" -}}
{{- if kindIs "map" . -}}map
{{- else if kindIs "slice" . -}}list
{{- else if kindIs "string" . -}}string
{{- else if kindIs "bool" . -}}boolean
{{- else -}}number
{{- end -}}
{{- end }}

{{/*
Fail on a null item in any list under a values node, at any depth, naming its
path (issue #198): the single home of "a null list item fails", passthrough
surfaces included — a list the chart hands to a manifest verbatim (tolerations,
extraContainers, a container's args) is no more valid with a null in it. A null
map value is left alone: it is unset, for the chart as for the API server.
Recursive: a map recurses into each value, a list into each item.
Usage: {{- include "global-chart.rejectNullInLists" (dict "value" .Values.workloads "errCtx" "workloads") -}}
*/}}
{{- define "global-chart.rejectNullInLists" -}}
{{- $errCtx := .errCtx -}}
{{- if kindIs "slice" .value -}}
  {{- range $i, $item := .value -}}
    {{- $itemCtx := printf "%s[%d]" $errCtx $i -}}
    {{- include "global-chart.rejectNull" (dict "value" $item "errCtx" $itemCtx) -}}
    {{- include "global-chart.rejectNullInLists" (dict "value" $item "errCtx" $itemCtx) -}}
  {{- end -}}
{{- else if kindIs "map" .value -}}
  {{- range $key, $item := .value -}}
    {{- include "global-chart.rejectNullInLists" (dict "value" $item "errCtx" (include "global-chart.childValuesPath" (list $errCtx $key))) -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate that no list in values carries a null item, and that no item of a list
the chart reads carries a null in a field it needs (issue #198). Two parts:
- rejectNullInLists over the whole of .Values: a null item fails anywhere,
  passthrough lists included, naming its path;
- the required fields of the lists nullItemFields names: its root lists once,
  its owner lists for every owner podSpecOwners lists, its workload lists for
  every workload among them.
Those helpers skip a null item or field instead of reading through it, so this
is the one error such a null reaches, whatever order Helm renders the templates
in (isNamedEntry is their skip). Runs in validate.yaml right after
validateValueTypes, which leaves it lists and maps of the type it reads. A
root-level list only one template reads (ingress, externalSecrets data, keda
triggers, route rules) gets its required fields checked by that template,
which has the path at hand.
Called from validate.yaml. Emits nothing on success.
*/}}
{{- define "global-chart.validateNullItems" -}}
{{- $root := . -}}
{{- $fields := include "global-chart.nullItemFields" . | fromYaml -}}
{{- include "global-chart.rejectNullInLists" (dict "value" .Values "errCtx" "") -}}
{{- range $path, $required := $fields.root -}}
  {{- include "global-chart.rejectNullItemsAt" (dict "value" $root.Values "path" (splitList "." $path) "errCtx" "" "required" $required) -}}
{{- end -}}
{{- range $owner := (include "global-chart.podSpecOwners" . | fromJsonArray) -}}
  {{- $scopes := list $fields.owner -}}
  {{- if eq $owner.kind "workload" -}}
    {{- $scopes = append $scopes $fields.workload -}}
  {{- end -}}
  {{- range $scope := $scopes -}}
    {{- range $path, $required := $scope -}}
      {{- include "global-chart.rejectNullItemsAt" (dict "value" $owner.spec "path" (splitList "." $path) "errCtx" $owner.path "required" $required) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
The lists validateNullItems checks, each with the item fields it needs: a
dotted path from the root of values (root), from every pod-spec owner (owner),
or from a workload only (workload); `x[]` steps into every item of list x, `*`
into every entry of a map of named entries.
Every path must be a list of maps in valuesShape: the two answer different
questions (a null field vs. a wrong type) over the same nodes, and
`make null-sweep-preflight` (also run by `make null-sweep`) fails a path
valuesShape does not read as such (issue #238). One direction only: a list of maps valuesShape adds
may have no required field, so it does not have to be here.
Read only by validateNullItems.
*/}}
{{- define "global-chart.nullItemFields" -}}
root:
  global.imagePullSecrets: [name]
  rbacs.roles: [name]
owner:
  imagePullSecrets: [name]
  volumes: [name]
  volumeMounts: [name, mountPath]
  externalSecrets: [name]
  dnsConfig.options: [name]
workload:
  volumeClaimTemplates: [name, size]
  service.extraPorts: [name, port, targetPort]
  extraServices.*.ports: [name, port, targetPort]
  mountedConfigFiles.files: [name]
  mountedConfigFiles.bundles[].files: [name]
{{- end }}

{{/*
rejectNullItems on the list at path (a list of keys, `x[]` stepping into every
item of list x, `*` into every value of a map) under value. A missing or null node on the way is unset: it
holds no list. Read only by validateNullItems.
*/}}
{{- define "global-chart.rejectNullItemsAt" -}}
{{- $args := . -}}
{{- if not .path -}}
  {{- include "global-chart.rejectNullItems" (dict "list" .value "errCtx" .errCtx "required" .required) -}}
{{- else if and (kindIs "map" .value) (eq (first .path) "*") -}}
  {{- range $key, $item := .value -}}
    {{- include "global-chart.rejectNullItemsAt" (dict "value" $item "path" (rest $args.path) "errCtx" (include "global-chart.childValuesPath" (list $args.errCtx $key)) "required" $args.required) -}}
  {{- end -}}
{{- else if kindIs "map" .value -}}
  {{- $key := trimSuffix "[]" (first .path) -}}
  {{- $ctx := include "global-chart.childValuesPath" (list .errCtx $key) -}}
  {{- if hasSuffix "[]" (first .path) -}}
    {{- range $i, $item := (default (list) (index .value $key)) -}}
      {{- include "global-chart.rejectNullItemsAt" (dict "value" $item "path" (rest $args.path) "errCtx" (printf "%s[%d]" $ctx $i) "required" $args.required) -}}
    {{- end -}}
  {{- else -}}
    {{- include "global-chart.rejectNullItemsAt" (dict "value" (index .value $key) "path" (rest .path) "errCtx" $ctx "required" .required) -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate that all generated resource names are unique after truncation.
Checks within each resource kind: workloads, CronJobs, Jobs (hooks),
ServiceAccounts, ConfigMaps, Secrets, ExternalSecrets, SecretStores,
TriggerAuthentications, HTTPRoutes, TCPRoutes and UDPRoutes, NetworkPolicies,
Roles and RoleBindings, the hook-prerequisite copies included.
A kind's accumulator holds every name of that kind whatever derived it, because
collisions cross sources: $cmNames carries the workload's own ConfigMap, its
mounted config file ConfigMaps and its hook-prerequisite copy alike. A
workload named `<other>-md-cm-<file>` renders a ConfigMap under the very name
another workload's mounted file does — two manifests, one name, neither
invalid on its own.
Note: the remaining per-workload resources (Service, SA, HPA, ScaledObject,
PDB) share the workload's own name, so the workload name
check covers them. The other names that can reach them are a StatefulSet's
headless Service and an extra Service, generated or fixed (issue #381), Services
only: they go in $svcNames with every rendered normal Service, so an entry named
after one collides only when that entry renders a Service of its own (issue #222).
Called from validate.yaml.
*/}}
{{- define "global-chart.validateNameCollisions" -}}
{{- $root := . -}}
{{- $deployNames := dict -}}
{{- $svcNames := dict -}}
{{- $cronNames := dict -}}
{{- $hookNames := dict -}}
{{- $cmNames := dict -}}
{{- $secretNames := dict -}}
{{- $saNames := dict -}}
{{- $esNames := dict -}}
{{- $esOwnedNames := dict -}}

{{- /* 1. Workload resource names (trunc 63) */ -}}
{{- range $name, $deploy := .Values.workloads -}}
  {{- if eq (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- $depFullname := include "global-chart.deploymentFullname" (dict "root" $root "deploymentName" $name) -}}
    {{- include "global-chart.registerName" (dict "names" $deployNames "kind" (include "global-chart.workloadKind" $deploy) "name" $depFullname "owner" (include "global-chart.deploymentValuesPath" $name)) -}}
    {{- /* A StatefulSet's headless Service, <name>-headless, is a name another
           entry's own name can reach. It clashes only with a Service, so it goes
           in $svcNames beside the normal Services, not in $deployNames. */ -}}
    {{- range (include "global-chart.workloadServices" (dict "root" $root "deploymentName" $name "deploy" $deploy) | fromJsonArray) -}}
      {{- include "global-chart.registerName" (dict "names" $svcNames "kind" "Service" "name" .name "owner" (printf "%s.%s" (include "global-chart.deploymentValuesPath" $name) .path)) -}}
    {{- end -}}
    {{- if include "global-chart.isStatefulSet" $deploy -}}
      {{- include "global-chart.registerName" (dict "names" $svcNames "kind" "Service" "name" (include "global-chart.headlessServiceName" (dict "root" $root "deploymentName" $name)) "owner" (printf "%s (its headless Service)" (include "global-chart.deploymentValuesPath" $name))) -}}
    {{- end -}}

    {{- /* The workload's own ConfigMap and Secret both carry $depFullname. They
           cannot clash with each other or with another workload's — the name
           check above covers that — but they share $cmNames/$secretNames with the
           mounted config file copies and the hook-prerequisite copies, whose names
           are built by appending a suffix and so CAN land on a plain workload
           name. */ -}}
    {{- if $deploy.configMap -}}
      {{- include "global-chart.registerName" (dict "names" $cmNames "kind" "ConfigMap" "name" $depFullname "owner" (printf "%s.configMap" (include "global-chart.deploymentValuesPath" $name))) -}}
    {{- end -}}
    {{- if $deploy.secret -}}
      {{- include "global-chart.registerName" (dict "names" $secretNames "kind" "Secret" "name" $depFullname "owner" (printf "%s.secret" (include "global-chart.deploymentValuesPath" $name))) -}}
    {{- end -}}

    {{- /* Chart-created workload ServiceAccount: a root-level job that creates its
           own SA can land on this very name (both are <release>-<chart>-<key>) */ -}}
    {{- $deploySA := include "global-chart.deploymentServiceAccount" (dict "root" $root "deploymentName" $name "deployment" $deploy) | fromJson -}}
    {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" $deploySA "owner" (include "global-chart.deploymentValuesPath" $name)) -}}

    {{- /* 1a. Workload-scope CronJob names (trunc 52) — via deploymentCronJobName helper */ -}}
    {{- range $jobName, $job := $deploy.cronJobs -}}
      {{- if include "global-chart.isNonEmptyEntry" $job -}}
        {{- $jobFullname := include "global-chart.deploymentCronJobName" (dict "root" $root "deploymentName" $name "jobName" $jobName) -}}
        {{- $errCtx := include "global-chart.jobValuesPath" (dict "kind" "cronjob" "deploymentName" $name "jobName" $jobName) -}}
        {{- include "global-chart.registerName" (dict "names" $cronNames "kind" "CronJob" "name" $jobFullname "owner" $errCtx) -}}
        {{- $jobSA := include "global-chart.jobServiceAccount" (dict "root" $root "job" $job "deploy" $deploy "deployName" $name "jobFullname" $jobFullname "errCtx" $errCtx) | fromJson -}}
        {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" $jobSA "owner" $errCtx) -}}
      {{- end -}}
    {{- end -}}

    {{- /* 1b. Workload-scope Hook names (trunc 63) + prerequisite ConfigMap/Secret */ -}}
    {{- if $deploy.hooks -}}
      {{- /* Hook prerequisite ConfigMap (trunc 63) */ -}}
      {{- $hasDeployConfigMap := and $deploy.configMap (gt (len $deploy.configMap) 0) -}}
      {{- if $hasDeployConfigMap -}}
        {{- $hookConfigName := include "global-chart.hookPrereqConfigName" (dict "deploymentFullname" $depFullname) -}}
        {{- include "global-chart.registerName" (dict "names" $cmNames "kind" "ConfigMap" "name" $hookConfigName "owner" (printf "%s.configMap (hook prerequisite copy)" (include "global-chart.deploymentValuesPath" $name))) -}}
      {{- end -}}

      {{- /* Hook prerequisite Secret (trunc 63) */ -}}
      {{- $hasDeploySecret := and $deploy.secret (gt (len $deploy.secret) 0) -}}
      {{- if $hasDeploySecret -}}
        {{- $hookSecretName := include "global-chart.hookPrereqSecretName" (dict "deploymentFullname" $depFullname) -}}
        {{- include "global-chart.registerName" (dict "names" $secretNames "kind" "Secret" "name" $hookSecretName "owner" (printf "%s.secret (hook prerequisite copy)" (include "global-chart.deploymentValuesPath" $name))) -}}
      {{- end -}}

      {{- range (include "global-chart.hookEntries" $deploy.hooks | fromJsonArray) -}}
            {{- $hookType := .hookType -}}{{- $jobName := .name -}}
            {{- $command := index $deploy.hooks $hookType $jobName -}}
            {{- /* Canonical 4-part single-trunc name via shared helper — keeps validator byte-identical to hook.yaml (prior depFullname-based double-trunc only diverged for K8s-invalid trailing-dash names) */ -}}
            {{- $hookFullname := include "global-chart.deploymentHookName" (dict "root" $root "deploymentName" $name "hookType" $hookType "jobName" $jobName) -}}
            {{- $errCtx := include "global-chart.jobValuesPath" (dict "kind" "hook" "deploymentName" $name "hookType" $hookType "jobName" $jobName) -}}
            {{- include "global-chart.registerName" (dict "names" $hookNames "kind" "Job" "name" $hookFullname "owner" $errCtx) -}}
            {{- $hookSA := include "global-chart.jobServiceAccount" (dict "root" $root "job" $command "deploy" $deploy "deployName" $name "jobFullname" $hookFullname "errCtx" $errCtx) | fromJson -}}
            {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" $hookSA "owner" $errCtx) -}}
      {{- end -}}
    {{- end -}}

    {{- /* 1c. Mounted config file ConfigMaps — `files` and `bundles` share one
           name space, so a name used on both sides renders two ConfigMaps under
           one name with different content, and the pod gets whichever applied
           last. Registered in $cmNames, which also catches two workloads
           truncating to the same $depFullname. */ -}}
    {{- $mcf := default (dict) $deploy.mountedConfigFiles -}}
    {{- $mcHint := ". Give one of the two entries a different 'name'." -}}
    {{- /* A null file or bundle, or a null name, is validateNullItems' to report */ -}}
    {{- range $i, $f := (default (list) $mcf.files) -}}
      {{- if include "global-chart.isNamedEntry" $f -}}
      {{- $owner := printf "%s.mountedConfigFiles.files[%d] ('%s')" (include "global-chart.deploymentValuesPath" $name) $i $f.name -}}
      {{- include "global-chart.registerName" (dict "names" $cmNames "kind" "ConfigMap" "name" (include "global-chart.mountedConfigMapName" (dict "deploymentFullname" $depFullname "fileName" $f.name)) "owner" $owner "hint" $mcHint) -}}
      {{- end -}}
    {{- end -}}
    {{- range $bi, $b := (default (list) $mcf.bundles) -}}
      {{- range $fi, $f := (default (list) (default (dict) $b).files) -}}
        {{- if include "global-chart.isNamedEntry" $f -}}
        {{- $owner := printf "%s.mountedConfigFiles.bundles[%d].files[%d] ('%s')" (include "global-chart.deploymentValuesPath" $name) $bi $fi $f.name -}}
        {{- include "global-chart.registerName" (dict "names" $cmNames "kind" "ConfigMap" "name" (include "global-chart.mountedConfigMapName" (dict "deploymentFullname" $depFullname "fileName" $f.name)) "owner" $owner "hint" $mcHint) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}

  {{- end -}}
{{- end -}}

{{- /* 2. Root-level CronJob names (trunc 52) */ -}}
{{- range $name, $job := .Values.cronJobs -}}
  {{- if include "global-chart.isNonEmptyEntry" $job -}}
    {{- $jobFullname := include "global-chart.rootCronJobName" (dict "root" $root "name" $name) -}}
    {{- $errCtx := include "global-chart.jobValuesPath" (dict "kind" "cronjob" "jobName" $name) -}}
    {{- include "global-chart.registerName" (dict "names" $cronNames "kind" "CronJob" "name" $jobFullname "owner" $errCtx) -}}
    {{- $sa := include "global-chart.jobServiceAccount" (dict "root" $root "job" $job "jobFullname" $jobFullname "errCtx" $errCtx) | fromJson -}}
    {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" $sa "owner" $errCtx) -}}
  {{- end -}}
{{- end -}}

{{- /* 3. Root-level Hook names (trunc 63) */ -}}
{{- range (include "global-chart.hookEntries" .Values.hooks | fromJsonArray) -}}
      {{- $hookType := .hookType -}}{{- $name := .name -}}
      {{- $command := index $.Values.hooks $hookType $name -}}
      {{- $hookFullname := include "global-chart.hookfullname" (merge (dict "hookname" $hookType "jobname" $name) $root) -}}
      {{- $errCtx := include "global-chart.jobValuesPath" (dict "kind" "hook" "hookType" $hookType "jobName" $name) -}}
      {{- include "global-chart.registerName" (dict "names" $hookNames "kind" "Job" "name" $hookFullname "owner" $errCtx) -}}
      {{- $sa := include "global-chart.jobServiceAccount" (dict "root" $root "job" $command "jobFullname" $hookFullname "errCtx" $errCtx) | fromJson -}}
      {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" $sa "owner" $errCtx) -}}
{{- end -}}

{{- /* 4. ExternalSecrets and their hook-prerequisite copies (ADR 0007). The copy
       appends "-hook" to both the ExternalSecret name and its target, so a key
       or a target.name that already ends in "-hook" lands on it.
       $esOwnedNames holds the Secrets an ExternalSecret *owns*: two owners of
       one Secret is ErrSecretIsOwned, and the copy's deletion would take the
       other's Secret with it. A real target under Merge or None is written
       into, not owned, so several of them sharing a target stays legal — but
       not one a copy owns, which the copy's deletion would garbage-collect:
       those are checked against the copies alone, on a throwaway copy of
       $copyTargets, so that two of them still never meet each other. A target
       whose policy rewrites the Secret's data — Owner, the copy's included,
       and Orphan — also joins $secretNames, against the chart's own Secrets:
       Owner adopts a Helm Secret, the two overwrite each other's data and the
       ExternalSecret's deletion garbage-collects it (issue #153); Orphan
       fights the same way without the garbage collection (issue #161). Merge,
       CreateOrMerge and None stay out: Helm's patch keeps the keys the first
       two add, and None writes nothing (ADR 0013,
       docs/adr/0013-an-owner-externalsecret-target-cannot-be-a-chart-secret.md). */ -}}
{{- $consumers := include "global-chart.externalSecretHookConsumers" $root | fromJson -}}
{{- range $key, $secret := .Values.externalSecrets -}}
  {{- if include "global-chart.isNonEmptyEntry" $secret -}}
    {{- $nameCtx := dict "root" $root "key" $key "secret" $secret -}}
    {{- $owner := printf "externalSecrets.%s" $key -}}
    {{- include "global-chart.registerName" (dict "names" $esNames "kind" "ExternalSecret" "name" (include "global-chart.externalSecretName" $nameCtx) "owner" $owner) -}}
    {{- $target := include "global-chart.externalSecretTargetName" $nameCtx -}}
    {{- if eq (include "global-chart.externalSecretCreationPolicy" $secret) "Owner" -}}
      {{- include "global-chart.registerName" (dict "names" $esOwnedNames "kind" "Secret" "name" $target "owner" $owner) -}}
    {{- end -}}
    {{- if eq (include "global-chart.externalSecretRewritesTarget" $secret) "true" -}}
      {{- include "global-chart.registerName" (dict "names" $secretNames "kind" "Secret" "name" $target "owner" $owner) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $copyTargets := dict -}}
{{- range $key, $secret := .Values.externalSecrets -}}
  {{- if and (include "global-chart.isNonEmptyEntry" $secret) (hasKey $consumers $key) -}}
    {{- $nameCtx := dict "root" $root "key" $key "secret" $secret -}}
    {{- $owner := printf "externalSecrets.%s (hook prerequisite copy)" $key -}}
    {{- $copyTarget := include "global-chart.externalSecretHookTargetName" $nameCtx -}}
    {{- include "global-chart.registerName" (dict "names" $esNames "kind" "ExternalSecret" "name" (include "global-chart.externalSecretHookName" $nameCtx) "owner" $owner) -}}
    {{- include "global-chart.registerName" (dict "names" $esOwnedNames "kind" "Secret" "name" $copyTarget "owner" $owner) -}}
    {{- include "global-chart.registerName" (dict "names" $secretNames "kind" "Secret" "name" $copyTarget "owner" $owner) -}}
    {{- $_ := set $copyTargets $copyTarget $owner -}}
  {{- end -}}
{{- end -}}
{{- range $key, $secret := .Values.externalSecrets -}}
  {{- if and (include "global-chart.isNonEmptyEntry" $secret) (ne (include "global-chart.externalSecretCreationPolicy" $secret) "Owner") -}}
    {{- $target := include "global-chart.externalSecretTargetName" (dict "root" $root "key" $key "secret" $secret) -}}
    {{- include "global-chart.registerName" (dict "names" (deepCopy $copyTargets) "kind" "Secret" "name" $target "owner" (printf "externalSecrets.%s (%s)" $key (include "global-chart.externalSecretCreationPolicy" $secret))) -}}
  {{- end -}}
{{- end -}}

{{- /* 5. TriggerAuthentications (trunc 63): two keys sharing a long prefix
       truncate to one name, and a ScaledObject meant for the first reads the
       second's credentials (issue #117) */ -}}
{{- $taNames := dict -}}
{{- range $key, $auth := .Values.kedaTriggerAuthentications -}}
  {{- if include "global-chart.isNonEmptyEntry" $auth -}}
    {{- include "global-chart.registerName" (dict "names" $taNames "kind" "TriggerAuthentication" "name" (include "global-chart.kedaTriggerAuthName" (dict "root" $root "name" $key)) "owner" (printf "kedaTriggerAuthentications.%s" $key)) -}}
  {{- end -}}
{{- end -}}

{{- /* 5b. Gateway API routes (trunc 63, issues #194, #195), one accumulator
       per kind: a TCPRoute and a UDPRoute may share a name, two TCPRoutes may
       not, and two keys sharing a long prefix truncate to one. The HTTPRoutes:
       the single httpRoute is the fullname itself, which an httpRoutes key can
       truncate back onto */ -}}
{{- $httpRouteNames := dict -}}
{{- range (include "global-chart.httpRouteEntries" $root | fromJsonArray) -}}
  {{- include "global-chart.registerName" (dict "names" $httpRouteNames "kind" "HTTPRoute" "name" .name "owner" .errCtx) -}}
  {{- if (default (dict) .route.basicAuth).enabled -}}
    {{- include "global-chart.registerName" (dict "names" $secretNames "kind" "Secret" "name" (include "global-chart.httpRouteBasicAuthSecretName" .name) "owner" (printf "%s.basicAuth" .errCtx)) -}}
  {{- end -}}
{{- end -}}
{{- range (include "global-chart.l4RouteKinds" $root | fromJsonArray) -}}
  {{- $routeNames := dict -}}
  {{- $kind := .kind -}}
  {{- $field := .field -}}
  {{- range $key, $route := (index $root.Values $field) -}}
    {{- if not (kindIs "invalid" $route) -}}
    {{- include "global-chart.registerName" (dict "names" $routeNames "kind" $kind "name" (include "global-chart.gatewayRouteName" (dict "root" $root "key" $key)) "owner" (printf "%s.%s" $field $key)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /* 5c. NetworkPolicies (trunc 63, issue #382): a networkPolicies key can be a
       workload's, whose own NetworkPolicy then has the same name. Only the
       policies that render count: a workload without one leaves its name free */ -}}
{{- $npNames := dict -}}
{{- range $name, $deploy := .Values.workloads -}}
  {{- if and (eq (include "global-chart.deploymentEnabled" $deploy) "true") (default (dict) $deploy.networkPolicy).enabled -}}
    {{- include "global-chart.registerName" (dict "names" $npNames "kind" "NetworkPolicy" "name" (include "global-chart.deploymentFullname" (dict "root" $root "deploymentName" $name)) "owner" (printf "%s.networkPolicy" (include "global-chart.deploymentValuesPath" $name))) -}}
  {{- end -}}
{{- end -}}
{{- range $key, $np := .Values.networkPolicies -}}
  {{- if not (kindIs "invalid" $np) -}}
    {{- include "global-chart.registerName" (dict "names" $npNames "kind" "NetworkPolicy" "name" (include "global-chart.networkPolicyName" (dict "root" $root "key" $key)) "owner" (printf "networkPolicies.%s" $key)) -}}
  {{- end -}}
{{- end -}}

{{- /* 6. rbacs.roles (issue #122): the Role name is used verbatim, the RoleBinding
       drops a trailing -role, and the default <name>-sa is truncated — each can
       land on another entry's. The SA joins $saNames, against every other
       chart-created one. */ -}}
{{- $roleNames := dict -}}
{{- $bindingNames := dict -}}
{{- range $i, $role := (default (dict) .Values.rbacs).roles -}}
  {{- /* A null role or name is rbac.yaml's and validateNullItems' to report */ -}}
  {{- if include "global-chart.isNamedEntry" $role -}}
  {{- $owner := printf "rbacs.roles[%d] ('%s')" $i $role.name -}}
  {{- include "global-chart.registerName" (dict "names" $roleNames "kind" "Role" "name" $role.name "owner" $owner) -}}
  {{- /* SA before RoleBinding: the binding keeps fewer characters of the role
         name, so two names whose default SA truncates alike always clash on the
         binding too — checked first, it would blame the wrong kind */ -}}
  {{- $sa := include "global-chart.rbacServiceAccount" $role | fromJson -}}
  {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" $sa "owner" $owner) -}}
  {{- if $sa.name -}}
    {{- include "global-chart.registerName" (dict "names" $bindingNames "kind" "RoleBinding" "name" (include "global-chart.rbacRoleBindingName" $role.name) "owner" $owner) -}}
  {{- end -}}
  {{- end -}}
{{- end -}}
{{- /* 6b. Release secret stores (ADR 0025): the store is named after its key,
       verbatim, and the ServiceAccount it creates after serviceAccount.name,
       which can land on any other SA the chart creates. */ -}}
{{- $storeNames := dict -}}
{{- range $key, $store := .Values.secretStores -}}
  {{- if include "global-chart.isNonEmptyEntry" $store -}}
    {{- $owner := printf "secretStores.%s" $key -}}
    {{- include "global-chart.registerName" (dict "names" $storeNames "kind" "SecretStore" "name" $key "owner" $owner) -}}
    {{- $sa := include "global-chart.secretStoreServiceAccount" (dict "key" $key "store" $store) | fromJson -}}
    {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" $sa "owner" (printf "%s.serviceAccount" $owner)) -}}
  {{- end -}}
{{- end -}}
{{- /* 7. The hook-prerequisite copies of rbacs.roles (ADR 0010), after every
       real name so the copy is the one blamed. <name>-hook lands on an entry
       already named so, and a name at its limit truncates back onto its own
       real one — a copy sharing the real name would delete it under
       hook-succeeded. The copied SA is registered in 8, with every SA copy. */ -}}
{{- $rbacConsumers := include "global-chart.rbacHookConsumers" $root | fromJson -}}
{{- /* The copy's name derives from the real one, so neither serviceAccount.name
       nor create: false is a way out: the name has to change */ -}}
{{- $copyHint := ". A hook-prerequisite copy is named after its real resource plus '-hook', truncated to the same limit (ADR 0010): shorten the name so the copy fits, or rename the entry it lands on." -}}
{{- range $i, $role := (default (dict) .Values.rbacs).roles -}}
  {{- if and (include "global-chart.isNamedEntry" $role) (hasKey $rbacConsumers $role.name) -}}
    {{- $owner := printf "rbacs.roles[%d] ('%s') (hook prerequisite copy)" $i $role.name -}}
    {{- include "global-chart.registerName" (dict "names" $roleNames "kind" "Role" "name" (include "global-chart.rbacRoleHookName" $role.name) "owner" $owner "hint" $copyHint) -}}
    {{- include "global-chart.registerName" (dict "names" $bindingNames "kind" "RoleBinding" "name" (include "global-chart.rbacRoleBindingHookName" $role.name) "owner" $owner "hint" $copyHint) -}}
  {{- end -}}
{{- end -}}
{{- /* 8. The hook-prerequisite copy of every ServiceAccount the release
       creates that a hook runs as (ADR 0010, ADR 0011), under the same rule and
       after every real name: <sa>-hook lands on another SA the chart creates, or
       truncates back onto its own real name. Blamed on the SA's creator. */ -}}
{{- $releaseSAs := include "global-chart.releaseServiceAccounts" $root | fromJson -}}
{{- range $saName, $_ := (include "global-chart.serviceAccountHookConsumers" (dict "root" $root) | fromJson) -}}
  {{- include "global-chart.registerSAName" (dict "names" $saNames "sa" (dict "create" true "name" (include "global-chart.serviceAccountCopyName" (dict "root" $root "name" $saName))) "owner" (printf "%s (hook prerequisite copy)" (index $releaseSAs $saName).owner) "hint" (replace "(ADR 0010)" "(ADR 0011)" $copyHint)) -}}
{{- end -}}
{{- /* 9. The hook-prerequisite copy of a release secret store (ADR 0025),
       under the same rule: <key>-hook lands on another store's key, or a key
       at 253 truncates back onto its own. Its ServiceAccount copy is in 8. */ -}}
{{- range $key, $_ := (include "global-chart.secretStoreHookConsumers" $root | fromJson) -}}
  {{- include "global-chart.registerName" (dict "names" $storeNames "kind" "SecretStore" "name" (include "global-chart.secretStoreHookName" $key) "owner" (printf "secretStores.%s (hook prerequisite copy)" $key) "hint" (replace "(ADR 0010)" "(ADR 0025)" $copyHint)) -}}
{{- end -}}

{{- end }}

{{/*
Record a generated resource name and fail if something else already generated
that name for the same kind.

Two manifests of one kind sharing a name is the collision Kubernetes never
reports: each manifest is valid on its own, `helm template` renders both, and
the apply simply keeps the last one. So it has to be caught here.

Every collision check in validateNameCollisions routes through this, which is
what keeps the accumulators honest: a kind's dict holds every name of that kind
regardless of which values derived it, and a new source of names is one call,
not another copy of fail + set.

Accepts: names (the accumulator dict, mutated in place), kind (the Kubernetes
kind, for the message), name (the generated name), owner (human-readable source,
stored and quoted in the message), hint (optional remediation sentence; it is
appended verbatim, so start it with its separator: ". Give …").
*/}}
{{- define "global-chart.registerName" -}}
{{- $names := .names -}}
{{- if hasKey $names .name -}}
  {{- fail (printf "Name collision: %s '%s' generated by %s conflicts with %s%s" .kind .name .owner (index $names .name) (default "" .hint)) -}}
{{- end -}}
{{- $_ := set $names .name .owner -}}
{{- end }}

{{/*
Record a chart-created ServiceAccount name and fail if something else already
creates one under it. Two ServiceAccount manifests sharing a name render fine and
break the install itself ("already exists"), halfway through the release.

Only *created* SAs are registered: several jobs pointing at one existing SA, or at
the workload's, is the normal way to share an identity. The hook-prerequisite
copies of ADR 0010 and ADR 0011 have their own name, <sa>-hook, and are
registered too.

Does not delegate to registerName: an SA is *created for* an owner rather than
generated by one, and the message says so (pinned by validate_test.yaml). The
shared part is the two lines of hasKey + set, which is less than the
parameterisation that unifying the two wordings would cost.

Accepts: names (the accumulator dict, mutated in place), sa (any resolver
result from _serviceaccount-helpers.tpl: .create + .name), owner
(human-readable source, used in the message), hint (optional: replaces the
default advice, for an owner it does not fit — a hook-prerequisite copy takes
its name from the real SA, so it can be given neither). Only a created, named
SA is registered, so callers pass the result whatever its create.
*/}}
{{- define "global-chart.registerSAName" -}}
{{- $names := .names -}}
{{- $sa := .sa -}}
{{- if and $sa.create $sa.name -}}
  {{- if hasKey $names $sa.name -}}
    {{- fail (printf "Name collision: ServiceAccount '%s' created for %s conflicts with the one created for %s%s" $sa.name .owner (index $names $sa.name) (default ". Give one of them an explicit serviceAccount.name, or set serviceAccount.create: false to bind the existing one." .hint)) -}}
  {{- end -}}
  {{- $_ := set $names $sa.name .owner -}}
{{- end -}}
{{- end }}

{{/*
The rules of a StatefulSet's name and claim templates (ADR 0020), for every
enabled entry with kind: StatefulSet:
- <fullname>-<key> is at most 52 characters, checked before the 63-character
  cut. Every pod carries controller-revision-hash: <name>-<hash>, the hash a
  decimal uint32 of up to 10 characters, and a label value holds 63: past 52 a
  pod is created or not depending on the hash. Truncating only the StatefulSet
  would split its name from its Service and HPA, so it fails instead;
- a claim template becomes a pod volume of its own name, so it must not take a
  name podVolumeNames lists (an externalSecrets volume is resolveExternalSecretRefs'
  to check, in workload.yaml);
- some container mounts it (the main one, extraContainers, extraInitContainers),
  or the claim is storage provisioned and never used. A mount with no name could
  be any claim's: its null is validateNullItems', and this check stands down.
Unnamed claim templates are skipped (isNamedEntry), as validateNullItems names them.
Called from validate.yaml. Emits nothing on success.
*/}}
{{- define "global-chart.validateStatefulSets" -}}
{{- $root := . -}}
{{- range $name, $deploy := .Values.workloads -}}
  {{- if and (eq (include "global-chart.deploymentEnabled" $deploy) "true") (include "global-chart.isStatefulSet" $deploy) -}}
    {{- $errCtx := include "global-chart.deploymentValuesPath" $name -}}
    {{- $stsName := include "global-chart.deploymentUntruncatedName" (dict "root" $root "deploymentName" $name) -}}
    {{- if gt (len $stsName) 52 -}}
      {{- fail (printf "%s: a StatefulSet name is at most 52 characters, and '%s' has %d. The pods' controller-revision-hash label appends up to 11 to it, within the 63 of a label value. Shorten the key, or the fullname with fullnameOverride." $errCtx $stsName (len $stsName)) -}}
    {{- end -}}
    {{- $volumeNames := include "global-chart.podVolumeNames" (dict "values" $deploy "errCtx" $errCtx) | fromJson -}}
    {{- $mountNames := dict -}}
    {{- $unnamedMount := false -}}
    {{- range $c := concat (list $deploy) (default (list) $deploy.extraContainers) (default (list) $deploy.extraInitContainers) -}}
      {{- range (default (list) (default (dict) $c).volumeMounts) -}}
        {{- if include "global-chart.isNamedEntry" . -}}
          {{- $_ := set $mountNames .name true -}}
        {{- else -}}
          {{- $unnamedMount = true -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
    {{- range $i, $claim := (default (list) $deploy.volumeClaimTemplates) -}}
      {{- if include "global-chart.isNamedEntry" $claim -}}
        {{- if hasKey $volumeNames $claim.name -}}
          {{- fail (printf "%s.volumeClaimTemplates[%d]: '%s' is also the name of the pod volume of %s, and the claim becomes a pod volume of that name. Rename one of them." $errCtx $i $claim.name (index $volumeNames $claim.name)) -}}
        {{- end -}}
        {{- if not (or $unnamedMount (hasKey $mountNames $claim.name)) -}}
          {{- fail (printf "%s.volumeClaimTemplates[%d]: '%s' is mounted by no volumeMounts item of the pod's containers. Mount it, or drop the entry." $errCtx $i $claim.name) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate that the fullname fits the names it ends up leading (issue #120).
The fullname heads every generated name, and most of them are DNS subdomains,
which take anything Helm's release-name rule or the schema's override patterns
let through. Two kinds of name are stricter, and only some releases render them:
- a container name is a DNS-1123 label, so no dot. The fullname heads the
  container name of every enabled workload and of every root-level hook;
- a Service name is a DNS-1035 label, so it also starts with a letter. The
  fullname heads the name of every enabled workload's Service, and of its extra
  Services save those with a fixed name (issue #381).
A StatefulSet's headless Service, the only one left with service.enabled false,
is held to the leading letter only where the name can never be created, since
the values install elsewhere: from 1.34 the feature gate
RelaxedServiceNameValidation accepts a leading digit, by default from 1.36. The
version counts only when it is the cluster's: an offline render carries that of
the Helm binary, and lacks apiregistration.k8s.io/v1, which every API server
serves and Helm's built-in set does not have.
The constraint therefore depends on what the release renders — see
docs/adr/0009-the-fullname-constraint-follows-what-the-release-renders.md. A
cronjob-only release with a dotted name renders valid names today and keeps
rendering.
Uppercase is not checked: Helm rejects it in a release name and the schema in
the overrides. That also keeps helm-unittest's RELEASE-NAME default out of it.
Called from validate.yaml. Emits nothing on success.
*/}}
{{- define "global-chart.validateFullname" -}}
{{- $root := . -}}
{{- $fullname := include "global-chart.fullname" . -}}
{{- $label := "" -}}
{{- $service := "" -}}
{{- $headless := "" -}}
{{- range $name, $deploy := .Values.workloads -}}
  {{- if eq (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- if include "global-chart.isStatefulSet" $deploy -}}
      {{- $headless = include "global-chart.deploymentValuesPath" $name -}}
    {{- end -}}
    {{- $label = include "global-chart.deploymentValuesPath" $name -}}
    {{- range (include "global-chart.workloadServices" (dict "root" $root "deploymentName" $name "deploy" $deploy) | fromJsonArray) -}}
      {{- if .generatedName -}}
        {{- $service = include "global-chart.deploymentValuesPath" $name -}}
        {{- if not .primary -}}{{- $service = printf "%s.%s" $service .path -}}{{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- range (include "global-chart.hookEntries" .Values.hooks | fromJsonArray) -}}
  {{- $label = include "global-chart.jobValuesPath" (dict "kind" "hook" "hookType" .hookType "jobName" .name) -}}
{{- end -}}
{{- if and $label (contains "." $fullname) -}}
  {{- fail (printf "The fullname %q contains a dot, but %s names a container after it, and a container name is a DNS-1123 label. The dot comes from the release name or from nameOverride/fullnameOverride: set fullnameOverride to a name without dots." $fullname $label) -}}
{{- end -}}
{{- if and $service (regexMatch "^[0-9]" $fullname) -}}
  {{- fail (printf "The fullname %q starts with a digit, but %s renders a Service named after it, and a Service name is a DNS-1035 label, which starts with a letter. Set fullnameOverride to a name starting with a letter." $fullname $service) -}}
{{- end -}}
{{- $refuses := and (.Capabilities.APIVersions.Has "apiregistration.k8s.io/v1") (semverCompare "<1.34.0-0" .Capabilities.KubeVersion.Version) -}}
{{- if and $headless $refuses (regexMatch "^[0-9]" $fullname) -}}
  {{- fail (printf "The fullname %q starts with a digit, but %s renders a headless Service named after it, and Kubernetes %s takes only a DNS-1035 label as a Service name, which starts with a letter. Set fullnameOverride to a name starting with a letter." $fullname $headless .Capabilities.KubeVersion.Version) -}}
{{- end -}}
{{- end }}

{{/*
Fail unless a CRD the release renders is registered in the target cluster: the
single home of the capability check every opt-in custom resource goes through
(KEDA through requireKedaCrd, the Gateway API routes through
requireGatewayApiCrd). Without it the failure surfaces at apply as
the API server's "no matches for kind", which names neither the values key nor
the remedy.
.Capabilities.APIVersions carries the cluster's CRDs only during
install/upgrade; `helm template` and `helm lint` see the built-in set alone, so
an offline render needs `--api-versions <apiVersion>` (HELM_API_VERSIONS in the
Makefile, `capabilities.apiVersions` in the unit-test suites).
Params:
  root       - the chart context
  apiVersion - what .Capabilities.APIVersions.Has is asked: "group/version", or
               "group/version/Kind" when one version serves kinds a cluster may
               lack (TCPRoute and UDPRoute reach Gateway API v1 later than
               HTTPRoute)
  install    - the remedy, a sentence head ("Install KEDA")
  errCtx     - values path of the resource; leads the message
Usage: {{- include "global-chart.requireCrd" (dict "root" $root "apiVersion" "keda.sh/v1alpha1" "install" "Install KEDA" "errCtx" "workloads.foo.keda") -}}
*/}}
{{- define "global-chart.requireCrd" -}}
{{- $apiVersion := required "requireCrd: apiVersion is required" .apiVersion -}}
{{- if not (.root.Capabilities.APIVersions.Has $apiVersion) -}}
{{- fail (printf "%s: needs the CRD %s, which is not registered in the cluster. %s before installing this release, or render offline with --api-versions %s." (required "requireCrd: errCtx is required (the values path of the resource)" .errCtx) $apiVersion (required "requireCrd: install is required" .install) $apiVersion) -}}
{{- end -}}
{{- end }}

{{/*
requireCrd for a Gateway API route kind (issues #194, #196): the single home of
the group and version the chart renders (gateway.networking.k8s.io/v1, checked
per kind) and of the first Gateway API release serving each kind there, read
from the release manifests: HTTPRoute v1.0.0, TCPRoute and UDPRoute v1.6.0
(up to v1.5 they are v1alpha2, experimental only). A new kind is a row here.
Usage: {{- include "global-chart.requireGatewayApiCrd" (dict "root" $root "kind" "TCPRoute" "errCtx" "tcpRoutes.gps") -}}
*/}}
{{- define "global-chart.requireGatewayApiCrd" -}}
{{- $since := dict "HTTPRoute" "v1.0.0" "TCPRoute" "v1.6.0" "UDPRoute" "v1.6.0" -}}
{{- $kind := required "requireGatewayApiCrd: kind is required" .kind -}}
{{- if not (hasKey $since $kind) -}}
  {{- fail (printf "requireGatewayApiCrd: no release is known for kind %q; add its row" $kind) -}}
{{- end -}}
{{- include "global-chart.requireCrd" (dict "root" .root "apiVersion" (printf "gateway.networking.k8s.io/v1/%s" $kind) "install" (printf "Install the Gateway API CRDs, release %s or later (the first to serve %s at v1)," (index $since $kind) $kind) "errCtx" .errCtx) -}}
{{- end }}

{{/*
The active HPA targets of a workload's `autoscaling` map, as JSON: the ONE
home of "a target is active", read by validateAutoscalingConflict and by
hpa.yaml to build its metrics list. Never re-derive it inline — two templates
deriving one fact on their own is how issue #82 happened.

A target is active when it is set and `float64` reads it as positive; 0, ""
and an absent key all mean "this metric is off". Keys are `cpu` and `memory`,
the resource names, each carrying the raw value for printScalar: an int cast
here would truncate in silence. The schema admits only digits in a string
target, since `float64 "80%"` is 0 (ADR 0012,
docs/adr/0012-autoscaling-enabled-requires-an-active-metric.md).
Usage: {{ include "global-chart.hpaActiveTargets" $hpa | fromJson }}
*/}}
{{- define "global-chart.hpaActiveTargets" -}}
{{- $out := dict -}}
{{- range $res, $key := dict "cpu" "targetCPUUtilizationPercentage" "memory" "targetMemoryUtilizationPercentage" -}}
  {{- if and (hasKey $ $key) (gt (float64 (get $ $key)) 0.0) -}}
    {{- $_ := set $out $res (get $ $key) -}}
  {{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
Validate that a workload does not enable both the native HPA and KEDA, and
that an enabled HPA has an active target.
KEDA creates and owns its own HorizontalPodAutoscaler (the *derived HPA*) for
every ScaledObject, so a chart-rendered HPA on the same workload gives two
controllers writing spec.replicas.
The workload drops spec.replicas whenever autoscaling is enabled, so with no
active target neither side owns the count and Kubernetes defaults it to one
pod (issue #151, ADR 0012). The KEDA conflict fails first: it is the more
fundamental error, and fixing it can make the other moot.
Called from validate.yaml. Emits nothing on success.
*/}}
{{- define "global-chart.validateAutoscalingConflict" -}}
{{- range $name, $deploy := .Values.workloads -}}
  {{- if eq (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- $hpa := default (dict) $deploy.autoscaling -}}
    {{- $keda := default (dict) $deploy.keda -}}
    {{- if and $hpa.enabled $keda.enabled -}}
      {{- fail (printf "%s.autoscaling.enabled: true together with keda.enabled, and the two are mutually exclusive. KEDA creates and owns its own HorizontalPodAutoscaler for the ScaledObject; a chart-rendered HPA on the same workload would fight it. Disable one of the two." (include "global-chart.deploymentValuesPath" $name)) -}}
    {{- end -}}
    {{- if and $hpa.enabled (not (include "global-chart.hpaActiveTargets" $hpa | fromJson)) -}}
      {{- fail (printf "%s.autoscaling: enabled, but neither targetCPUUtilizationPercentage nor targetMemoryUtilizationPercentage is a positive number; without one no HPA renders and the workload runs a single replica. Set a target or disable autoscaling." (include "global-chart.deploymentValuesPath" $name)) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Fail a PDB whose minAvailable allows no voluntary eviction at the replica
owner's floor (issue #216, ADR 0021): kubectl drain and cluster-autoscaler
scale-down never finish on the node, and Kubernetes accepts the manifest in
silence.
- Only the form whose effect depends on the count fails: minAvailable as an
  integer >= the floor, or a percentage below 100% that rounds up to it.
  maxUnavailable: 0, "0%" and minAvailable: "100%" block at any count and are
  taken as meant; maxUnavailable never fails;
- percentages round up, as the disruption controller does
  (GetScaledValueFromIntOrPercent(…, true));
- the floor comes from replicaFloor, where an autoscaled workload idles. A
  floor of 0 skips the check: a workload with no pods blocks nothing.
shortcut: a KEDA floor of 0 skips the check though the workload blocks at 1
pod, upgrade if a scale-to-zero workload reports a stuck drain.
shortcut: under --skip-schema-validation a string count or a minAvailable digit
string with no "%" skips the check, as the schema rejects both, upgrade if
either gets a fallback guard.
Called from pdb.yaml, after minAvailable has gone through printScalar, so a
null has already failed naming its key. Emits nothing on success.
Usage: {{- include "global-chart.validatePdbEvictions" (dict "deploy" $deploy "pdb" $pdb "errCtx" $errCtx) }}
*/}}
{{- define "global-chart.validatePdbEvictions" -}}
{{- $floor := include "global-chart.replicaFloor" (dict "deploy" .deploy "errCtx" .errCtx) | fromJson -}}
{{- $min := .pdb.minAvailable -}}
{{- if and (kindIs "float64" $floor.count) (ge (int $floor.count) 1) (not (kindIs "invalid" $min)) -}}
  {{- $count := int $floor.count -}}
  {{- $needed := -1 -}}
  {{- if kindIs "string" $min -}}
    {{- $pct := trimSuffix "%" $min | atoi -}}
    {{- if and (hasSuffix "%" $min) (lt $pct 100) -}}
      {{- $needed = div (add (mul $pct $count) 99) 100 -}}
    {{- end -}}
  {{- else -}}
    {{- $needed = int $min -}}
  {{- end -}}
  {{- if ge $needed $count -}}
    {{- $at := ternary (printf "the default of %d replicas" $count) (printf "%s: %d" $floor.path $count) $floor.default -}}
    {{- fail (printf "%s.pdb.minAvailable: %s allows no voluntary eviction with %s, so kubectl drain and cluster-autoscaler scale-down never finish on its node. Lower it, or set maxUnavailable: 0 instead to block evictions on purpose." .errCtx (include "global-chart.printScalar" $min) $at) -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate a NetworkPolicy port's endPort as the API server does (issue #271):
endPort needs a numeric port, and may not be below it. The schema cannot
compare two fields, so it accepts both, and the API server refused them only
at apply. Ingress and egress rules alike, of a workload's networkPolicy and of
a networkPolicies entry: errCtx is the values path of the policy itself; the rest of a rule renders verbatim.
A rule or a port that is not a map is skipped: the schema rejects it, and
passthroughYaml renders it as written. A string port is a name to the API server, a
quoted number too; a string endPort is left to the API server, which refuses
it as a type.
Called from networkpolicy.yaml. Emits nothing on success.
Usage: {{- include "global-chart.validateNetworkPolicyPorts" (dict "np" $np "errCtx" (printf "networkPolicies.%s" $key)) }}
*/}}
{{- define "global-chart.validateNetworkPolicyPorts" -}}
{{- $errCtx := .errCtx -}}
{{- range $direction := list "ingress" "egress" -}}
  {{- $rules := get $.np $direction -}}
  {{- range $r, $rule := (kindIs "slice" $rules | ternary $rules list) -}}
    {{- $ports := (kindIs "map" $rule | ternary $rule dict).ports -}}
    {{- range $i, $port := (kindIs "slice" $ports | ternary $ports list) -}}
      {{- if eq (include "global-chart.isSet" (list $port "endPort")) "true" -}}
        {{- $path := printf "%s.%s[%d].ports[%d]" $errCtx $direction $r $i -}}
        {{- $end := include "global-chart.printScalar" $port.endPort -}}
        {{- if ne (include "global-chart.isSet" (list $port "port")) "true" -}}
          {{- fail (printf "%s.endPort: %s is set without port, which the API server rejects: a range starts at a numeric port. Set port, or drop endPort." $path $end) -}}
        {{- else if kindIs "string" $port.port -}}
          {{- fail (printf "%s.endPort: %s is set with the port '%s', a string, which the API server reads as a port name and rejects: a range starts at a numeric port. Set port to a number, or drop endPort." $path $end $port.port) -}}
        {{- else if kindIs "string" $port.endPort -}}
        {{- else if lt (float64 $port.endPort) (float64 $port.port) -}}
          {{- fail (printf "%s.endPort: %s is below port %s, which the API server rejects: the range ends at or after its first port." $path $end (include "global-chart.printScalar" $port.port)) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Fail on the rules of a direction a set policyTypes leaves out (issue #385):
the API server accepts the policy and ignores them, so values that read as an
allowlist leave that traffic open. Of a workload's networkPolicy and of a
networkPolicies entry alike: errCtx is the values path of the policy itself.
An empty list of rules holds none and passes; [{}] is one rule. An unset or
empty policyTypes is the caller's: derived on a workload, a fail on an entry.
Called from networkpolicy.yaml. Emits nothing on success.
Usage: {{- include "global-chart.validateNetworkPolicyDirections" (dict "np" $np "errCtx" (printf "networkPolicies.%s" $key)) }}
*/}}
{{- define "global-chart.validateNetworkPolicyDirections" -}}
{{- $np := .np -}}
{{- $errCtx := .errCtx -}}
{{- range $field, $type := dict "ingress" "Ingress" "egress" "Egress" -}}
  {{- if and $np.policyTypes (index $np $field) (not (has $type $np.policyTypes)) -}}
    {{- fail (printf "%s.%s: set, but policyTypes does not list %s, so Kubernetes ignores these rules. Add %s to policyTypes to enforce them, which blocks the %s traffic no rule allows, or drop them, which changes no traffic." $errCtx $field $type $type $field) -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate that a probe of the main container sets exactly one handler — exec,
httpGet, tcpSocket or grpc — as the API server requires (issue #288). The
schema closes the probe (ADR 0017) but leaves this rule between fields to the
templates (CODING_STANDARDS.md, *A rule the API server enforces is checked
against the API server*). A handler counts when isSet: a null one is unset, as
for the API server. The caller validates the probe as it renders it, through
passthroughYaml: without its null map values at any depth, timings included
(a null number is unset here, not a printScalar fail: the probe is rendered
whole, not printed field by field), and skips a probe left empty: {}, a probe
of nulls only and {httpGet: null} are no probe, as with the key removed. A
handler whose own keys are all null stays, as {} (dropNullsInPlace), and
counts: the API server then names its missing field. A probe inside
extraContainers stays open and with the API server (ADR 0017).
The handler list mirrors the handler properties of $defs/probe: a handler
the schema adds joins it.
Called from workload.yaml where the probe renders. Emits nothing on success.
Usage: {{- include "global-chart.validateProbeHandler" (dict "probe" . "errCtx" (printf "%s.livenessProbe" $errCtx)) }}
*/}}
{{- define "global-chart.validateProbeHandler" -}}
{{- $handlers := list "exec" "httpGet" "tcpSocket" "grpc" -}}
{{- $found := list -}}
{{- range $handlers -}}
  {{- if eq (include "global-chart.isSet" (list $.probe .)) "true" -}}
    {{- $found = append $found . -}}
  {{- end -}}
{{- end -}}
{{- if not $found -}}
  {{- fail (printf "%s: no handler. Set exactly one of %s." .errCtx (join ", " $handlers)) -}}
{{- else if gt (len $found) 1 -}}
  {{- fail (printf "%s: sets %s and %s, and a probe takes exactly one handler. Keep one." .errCtx (initial $found | join ", ") (last $found)) -}}
{{- end -}}
{{- end }}

{{/*
Validate that every named Service targetPort resolves to a container port the
chart declares.

A targetPort naming a port that no container declares is the one Service
misconfiguration Kubernetes accepts in silence: the Service is created, the pod
is Ready, and the port simply has no endpoints. It surfaces at request time, far
from its cause. Numbers need no check — a numeric targetPort reaches a pod port
whether or not the container declares it.
A name of the right port and the wrong protocol gets no endpoints either. Only
extraServices are held to it (issue #381): on `service` the same values install
with 5.2.0, so failing there waits for a major.
Called from validate.yaml. Emits nothing on success.
*/}}
{{- define "global-chart.validateServiceTargetPorts" -}}
{{- $root := . -}}
{{- range $name, $deploy := .Values.workloads -}}
  {{- if eq (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- $declared := dict -}}
    {{- range (include "global-chart.containerPorts" $deploy | fromJsonArray) -}}
      {{- $_ := set $declared .name .protocol -}}
    {{- end -}}
    {{- $known := keys $declared | sortAlpha | join ", " -}}
    {{- range $service := (include "global-chart.workloadServices" (dict "root" $root "deploymentName" $name "deploy" $deploy) | fromJsonArray) -}}
      {{- $spec := $service.spec -}}
      {{- $errCtx := printf "%s.%s" (include "global-chart.deploymentValuesPath" $name) $service.path -}}
      {{- if and $service.primary (kindIs "string" $spec.targetPort) (not (hasKey $declared (toString $spec.targetPort))) -}}
        {{- fail (printf "%s.targetPort: names the port '%s', which no container port declares (declared: %s). A Service port whose targetPort names nothing gets no endpoints. Use the port number, or a name one of the declared ports carries." $errCtx $spec.targetPort $known) -}}
      {{- end -}}
      {{- range $i, $port := (default (list) (index $spec $service.portsKey)) -}}
        {{- if and (kindIs "string" $port.targetPort) (not (hasKey $declared $port.targetPort)) -}}
          {{- fail (printf "%s.%s[%d].targetPort: names the port '%s', which no container port declares (declared: %s). A Service port whose targetPort names nothing gets no endpoints. Give it the port number instead, and it will be declared on the container under this name." $errCtx $service.portsKey $i $port.targetPort $known) -}}
        {{- end -}}
        {{- $protocol := include "global-chart.extraPortProtocol" $port -}}
        {{- if and (not $service.primary) (kindIs "string" $port.targetPort) (ne $protocol (get $declared (toString $port.targetPort))) -}}
          {{- /* not Breaking: extraServices is a new key (issue #381) */ -}}
          {{- fail (printf "%s.%s[%d].targetPort: names the port '%s', which the container declares as %s, and this Service port is %s. Kubernetes matches a named port by protocol too, so it gets no endpoints. Set protocol: %s, or give the port number." $errCtx $service.portsKey $i $port.targetPort (get $declared $port.targetPort) $protocol (get $declared $port.targetPort)) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate the Service side of a workload's ports against what the API server
rejects (issue #155), on every Service workloadServices lists: a declared port
may not repeat a port name or a port+protocol pair of another port of the same
Service, and may carry nodePort only on a NodePort or LoadBalancer Service. The
external-traffic fields are held to their Service types too (issue #381).

A template fail, not the schema: the primary port's defaults live in
servicePrimaryPort, an extra port's protocol in extraPortProtocol and the type
in serviceType, and the schema sees none of them. The ports come from
servicePorts, the one enumeration of the Service side. The pod side dedups in
containerPorts; the Service side has nothing to dedup into, since every port is
rendered.
Called from validate.yaml. Emits nothing on success.
*/}}
{{- define "global-chart.validateServicePorts" -}}
{{- $root := . -}}
{{- range $name, $deploy := .Values.workloads -}}
  {{- if eq (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- range $service := (include "global-chart.workloadServices" (dict "root" $root "deploymentName" $name "deploy" $deploy) | fromJsonArray) -}}
      {{- $spec := $service.spec -}}
      {{- $errCtx := printf "%s.%s" (include "global-chart.deploymentValuesPath" $name) $service.path -}}
      {{- $typeCtx := dict "type" (include "global-chart.serviceType" $spec) "path" $service.path -}}
      {{- range list "externalTrafficPolicy" "loadBalancerIP" "loadBalancerSourceRanges" -}}
        {{- include "global-chart.requireServiceType" (merge (dict "errCtx" $errCtx "node" $spec "field" .) $typeCtx) -}}
      {{- end -}}
      {{- range $i, $cidr := (default (list) $spec.loadBalancerSourceRanges) -}}
        {{- include "global-chart.rejectHostBits" (dict "errCtx" (printf "%s.loadBalancerSourceRanges[%d]" $errCtx $i) "cidr" $cidr) -}}
      {{- end -}}
      {{- $portNames := dict -}}
      {{- $portNumbers := dict -}}
      {{- range (include "global-chart.servicePorts" (dict (ternary "service" "extraService" $service.primary) $spec) | fromJsonArray) -}}
        {{- $number := printf "%s/%s" (include "global-chart.printScalar" .port) .protocol -}}
        {{- if lt (int .index) 0 -}}
          {{- $_ := set $portNames .name "service.portName" -}}
          {{- $_ := set $portNumbers $number "service.port" -}}
          {{- continue -}}
        {{- end -}}
        {{- $owner := printf "%s[%d]" $service.portsKey (int .index) -}}
        {{- include "global-chart.requireServiceType" (merge (dict "errCtx" (printf "%s.%s" $errCtx $owner) "node" (index $spec $service.portsKey (int .index)) "field" "nodePort") $typeCtx) -}}
        {{- if hasKey $portNames .name -}}
          {{- fail (printf "%s.%s.name: '%s' repeats the port name of %s. The API server rejects two Service ports with one name." $errCtx $owner .name (get $portNames .name)) -}}
        {{- end -}}
        {{- if hasKey $portNumbers $number -}}
          {{- fail (printf "%s.%s.port: %s repeats the port and protocol of %s. The API server rejects two Service ports with one port and protocol." $errCtx $owner $number (get $portNumbers $number)) -}}
        {{- end -}}
        {{- $_ := set $portNames .name $owner -}}
        {{- $_ := set $portNumbers $number $owner -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{/*
Fail when a Service field that is set sits on a type that does not take it
(issues #155, #381). The table below is the one home of which types take each
field and of what the others do with it. "Set" is isSet where the API server
rejects the field once present, and truthiness (emptyIsUnset) where "" or []
is unset to it.
Read only by validateServicePorts. Emits nothing on success.
Params:
  errCtx - values path of node; the field's path leads the message
  node   - the map holding the field
  field  - the field, a key of the table
  type   - the Service's type, from serviceType
  path   - the Service's key under the workload, from workloadServices
*/}}
{{- define "global-chart.requireServiceType" -}}
{{- $external := list "NodePort" "LoadBalancer" -}}
{{- $rejects := "which the API server rejects" -}}
{{- $rule := index (dict
      "externalTrafficPolicy" (dict "types" $external "noun" "externalTrafficPolicy" "effect" $rejects)
      "loadBalancerIP" (dict "types" (list "LoadBalancer") "noun" "loadBalancerIP" "effect" "where it has no effect" "emptyIsUnset" true)
      "loadBalancerSourceRanges" (dict "types" (list "LoadBalancer") "noun" "loadBalancerSourceRanges" "effect" $rejects "emptyIsUnset" true)
      "nodePort" (dict "types" $external "noun" "a nodePort" "effect" $rejects)
    ) .field -}}
{{- $isSet := eq (include "global-chart.isSet" (list .node .field)) "true" -}}
{{- if and $isSet (not (and $rule.emptyIsUnset (empty (index .node .field)))) (not (has .type $rule.types)) -}}
  {{- $errCtx := required "requireServiceType: errCtx is required (the values path of node)" .errCtx -}}
  {{- fail (printf "%s.%s: set on a %s Service, %s: only a %s Service takes %s. Drop %s, or set %s.type." $errCtx .field .type $rule.effect (join " or " $rule.types) $rule.noun .field .path) -}}
{{- end -}}
{{- end }}

{{/*
Fail on a CIDR with bits set past its prefix length (198.51.100.7/24), which
the schema's pattern cannot see and the API server refuses by default from
Kubernetes 1.36 (feature gate StrictIPCIDRValidation). Older versions take it,
and the chart fails there too: the range is ambiguous, the network or the one
address, and the message gives both.
An address is a list of groups, 8-bit decimal ones or 16-bit hexadecimal ones,
"::" standing for the zeros that make eight. The groups are masked one by one,
since Sprig has no bitwise operator.
Anything else than an address and a prefix length, which only
--skip-schema-validation lets through, is left to the API server.
Read only by validateServicePorts. Emits nothing on success.
Params:
  errCtx - values path of the item; leads the message
  cidr   - the item
*/}}
{{- define "global-chart.rejectHostBits" -}}
{{- if regexMatch "^([0-9.]+|[0-9a-fA-F:]+)/[0-9]{1,3}$" .cidr -}}
{{- $address := splitList "/" .cidr | first -}}
{{- $prefix := .cidr | trimPrefix $address | trimPrefix "/" | int -}}
{{- $v6 := contains ":" $address -}}
{{- $width := ternary 16 8 $v6 -}}
{{- $groups := splitList "." $address -}}
{{- if $v6 -}}
  {{- $halves := splitList "::" $address -}}
  {{- $head := without (splitList ":" (first $halves)) "" -}}
  {{- $tail := without (splitList ":" (join ":" (rest $halves))) "" -}}
  {{- $zeros := list -}}
  {{- range until (max 0 (sub 8 (add (len $head) (len $tail))) | int) -}}{{- $zeros = append $zeros "0" -}}{{- end -}}
  {{- $groups = concat $head $zeros $tail -}}
{{- end -}}
{{- $network := list -}}
{{- $hostBits := false -}}
{{- range $i, $group := $groups -}}
  {{- $value := int (ternary (printf "0x%s" $group) $group $v6) -}}
  {{- $size := 1 -}}
  {{- range until (sub $width (min $width (max 0 (sub $prefix (mul $i $width)))) | int) -}}{{- $size = mul $size 2 -}}{{- end -}}
  {{- $past := mod $value $size -}}
  {{- $hostBits = or $hostBits (ne (int $past) 0) -}}
  {{- $network = append $network (printf (ternary "%x" "%d" $v6) (sub $value $past)) -}}
{{- end -}}
{{- if $hostBits -}}
  {{- $networkAddress := join (ternary ":" "." $v6) $network -}}
  {{- if $v6 -}}{{- $networkAddress = regexReplaceAll "(:0)+$" $networkAddress "::" -}}{{- end -}}
  {{- /* not Breaking: loadBalancerSourceRanges is new (issue #381) */ -}}
  {{- fail (printf "%s: %s has bits set past its prefix length, which Kubernetes rejects from 1.36. Write %s/%d for the network, or %s/%d for the one address." (required "rejectHostBits: errCtx is required (the values path of the item)" .errCtx) .cidr $networkAddress $prefix $address (ternary 128 32 $v6)) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Validate that no two mounts of a container land on one mountPath (issue #182).
The API server rejects the pod at apply ("must be unique"), which under Argo CD
surfaces as a failed sync well after lint and template have passed. It compares
the mountPath strings as written, and so does this check: /etc/app and
/etc/app/ are two paths to both, a nested path (/etc/app and /etc/app/a.conf)
is legal, and the subPath plays no part. Only the main container:
extraContainers and init containers carry their own volumeMounts verbatim.
An empty path is skipped: the schema, or the source's required, reports it.
Called from containerVolumeMounts, the single home of the list. Emits nothing
on success.
Params:
  errCtx - values path of the container's owner
  mounts - list of {mount (a volumeMount map), owner (its values path, relative to errCtx)}
*/}}
{{- define "global-chart.validateMountPaths" -}}
{{- $seen := dict -}}
{{- range .mounts -}}
  {{- /* A null mount is validateNullItems' to report */ -}}
  {{- $path := (default (dict) .mount).mountPath | default "" | toString -}}
  {{- if $path -}}
    {{- if hasKey $seen $path -}}
      {{- fail (printf "%s: %s mounts on '%s', which %s already mounts. The API server rejects two mounts on one path in a container: give each its own mountPath." $.errCtx .owner $path (get $seen $path)) -}}
    {{- end -}}
    {{- $_ := set $seen $path .owner -}}
  {{- end -}}
{{- end -}}
{{- end }}
