{{/*
Naming and labels. Every generated name has its helper here, with its
truncation constant.

Name limits. Kubernetes caps a name at 63 characters, so most resources
truncate there. Eight exceptions, each owned by a name helper in this file (the
StatefulSet's by validateStatefulSets, the two key-named ones by
values.schema.json):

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
*/}}

{{/*
Truncate a generated name to a limit and drop what the cut leaves dangling.
Every truncated name goes through here, so the trim rule has one home.
The trim is a regex over [-._], not `trimSuffix "-"`: a cut can land on a `.`
(through a dotted release name) or a `_` (the chart label's `+` replacement),
and `trimSuffix "-" | trimSuffix "."` still turns `a-.` into an invalid `a-`.
None of the three may end a name, a label or a label value (issue #120).
Usage: {{ include "global-chart.truncName" (list $name 63) }}
*/}}
{{- define "global-chart.truncName" -}}
{{- regexReplaceAll "[-._]+$" (trunc (index . 1) (index . 0)) "" -}}
{{- end }}

{{/*
Expand the name of the chart.
*/}}
{{- define "global-chart.name" -}}
{{- include "global-chart.truncName" (list (default .Chart.Name .Values.nameOverride) 63) }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "global-chart.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- include "global-chart.truncName" (list .Values.fullnameOverride 63) }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- include "global-chart.truncName" (list .Release.Name 63) }}
{{- else }}
{{- include "global-chart.truncName" (list (printf "%s-%s" .Release.Name $name) 63) }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "global-chart.chart" -}}
{{- include "global-chart.truncName" (list (printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_") 63) }}
{{- end }}

{{/*
Merge the label sources of one resource into a single map and render it.
Params: root · owned (the chart's own labels, as rendered YAML) · own (optional map
of the caller's extra labels, e.g. podLabels).
Precedence: the caller's own > the chart's identity labels > global.commonLabels.
The chart's identity labels win because the selectors are built from them alone
(`selectorLabels` / `deploymentSelectorLabels` never see commonLabels): letting a
common label overwrite `app.kubernetes.io/name` used to make the pod template stop
matching its own workload's selector.
Like renderAnnotations, this exists so the sources are never concatenated: two
blocks that name the same label put the key in the manifest twice, which Helm
accepts and `kubeconform -strict` rejects. `mergeOverwrite`, not `merge`, for the
empty-string reason given there. Each map is merged without its null values
(passthroughYaml, issue #294): a null own label is unset and leaves the common
one in place, as the key removed.
*/}}
{{- define "global-chart.mergeLabels" -}}
{{- $common := (include "global-chart.passthroughYaml" (default (dict) .root.Values.global).commonLabels | fromYaml) -}}
{{- $merged := mergeOverwrite $common (fromYaml .owned) -}}
{{- toYaml (mergeOverwrite $merged (include "global-chart.passthroughYaml" .own | fromYaml)) -}}
{{- end }}

{{/*
Common labels (for resources that belong to no workload, like Ingress)
*/}}
{{- define "global-chart.labels" -}}
{{- include "global-chart.mergeLabels" (dict "root" . "owned" (include "global-chart.chartOwnedLabels" .)) -}}
{{- end }}

{{- define "global-chart.chartOwnedLabels" -}}
helm.sh/chart: {{ include "global-chart.chart" . }}
{{ include "global-chart.selectorLabels" . }}
{{- with .Chart.AppVersion }}
app.kubernetes.io/version: {{ . | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
{{- end }}

{{/*
Selector labels (base, without component)
*/}}
{{- define "global-chart.selectorLabels" -}}
app.kubernetes.io/name: {{ include "global-chart.name" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end }}

{{/*
Create a workload-specific fully qualified name.
Usage: {{ include "global-chart.deploymentFullname" (dict "root" . "deploymentName" $name) }}
*/}}
{{- define "global-chart.deploymentFullname" -}}
{{- include "global-chart.truncName" (list (include "global-chart.deploymentUntruncatedName" .) 63) -}}
{{- end }}

{{/*
<fullname>-<workload key> before the 63-character cut: what deploymentFullname
truncates, and what validateStatefulSets holds to 52 for a StatefulSet (ADR 0020).
Usage: {{ include "global-chart.deploymentUntruncatedName" (dict "root" . "deploymentName" $name) }}
*/}}
{{- define "global-chart.deploymentUntruncatedName" -}}
{{- printf "%s-%s" (include "global-chart.fullname" .root) .deploymentName -}}
{{- end }}

{{/*
Selector labels for a specific workload (includes workload name for uniqueness).
Usage: {{ include "global-chart.deploymentSelectorLabels" (dict "root" . "deploymentName" $name) }}
*/}}
{{- define "global-chart.deploymentSelectorLabels" -}}
app.kubernetes.io/name: {{ include "global-chart.name" .root | quote }}
app.kubernetes.io/instance: {{ .root.Release.Name | quote }}
app.kubernetes.io/component: {{ .deploymentName | quote }}
{{- end }}

{{/*
Common labels for a specific workload.
Usage: {{ include "global-chart.deploymentLabels" (dict "root" . "deploymentName" $name) }}
Pass an optional "own" map (podLabels) to fold it into the same merge instead of
appending a second block after this one. The selector labels win over "own": a
podLabels key that replaced one would make the pod template stop matching the
workload's selector, which the API server rejects (issue #244). The rest of "own"
keeps winning over the chart's labels, as mergeLabels states.
*/}}
{{- define "global-chart.deploymentLabels" -}}
{{- /* own keeps its nulls here: mergeLabels drops them, and the selector labels win either way */ -}}
{{- $own := mergeOverwrite (deepCopy (default (dict) .own)) (include "global-chart.deploymentSelectorLabels" . | fromYaml) -}}
{{- include "global-chart.mergeLabels" (dict "root" .root "own" $own "owned" (include "global-chart.deploymentOwnedLabels" .)) -}}
{{- end }}

{{- define "global-chart.deploymentOwnedLabels" -}}
helm.sh/chart: {{ include "global-chart.chart" .root }}
{{ include "global-chart.deploymentSelectorLabels" . }}
{{- with .root.Chart.AppVersion }}
app.kubernetes.io/version: {{ . | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .root.Release.Service | quote }}
{{- end }}

{{/*
Whether a workload renders: an entry that is not an *empty entry*
(isNonEmptyEntry, issue #305), with enabled true or unset. The one test of a
workload walk: an empty entry, null included, is "false", so a caller needs no
presence test of its own.
Usage: {{ include "global-chart.deploymentEnabled" $deploy }}
Returns the string "true" or "false".
*/}}
{{- define "global-chart.deploymentEnabled" -}}
{{- if include "global-chart.isNonEmptyEntry" . -}}
{{- ternary .enabled true (eq (include "global-chart.isSet" (list . "enabled")) "true") -}}
{{- else -}}false{{- end -}}
{{- end }}

{{/*
Check if a workload's Service is enabled. Defaults to true if the field is not
set. Sits next to deploymentEnabled because it answers the same question one
level down, takes its argument the same way, and every call site asks both in
the same breath.
Usage: {{ include "global-chart.serviceEnabled" $svc }}
Input: the workload's service map, already defaulted to (dict) by the caller.
Returns the string "true" or "false".
*/}}
{{- define "global-chart.serviceEnabled" -}}
{{- ternary .enabled true (eq (include "global-chart.isSet" (list . "enabled")) "true") -}}
{{- end }}

{{/*
Name of a StatefulSet's governing headless Service, <deploymentFullname>-headless
(ADR 0020). Not truncated: a StatefulSet's fullname is held to 52 characters by
validateStatefulSets, so the name stays within the 63 of a DNS-1035 label.
Usage: {{ include "global-chart.headlessServiceName" (dict "root" $root "deploymentName" $name) }}
*/}}
{{- define "global-chart.headlessServiceName" -}}
{{- printf "%s-headless" (include "global-chart.deploymentFullname" .) -}}
{{- end }}

{{/*
Name of an extra Service of a workload (issue #381): its own `name`, verbatim
and never truncated (the schema holds it to a DNS-1035 label of 63), or
<deploymentFullname>-<key>, truncated at 63. A null or "" name is unset.
Usage: {{ include "global-chart.extraServiceName" (dict "root" $root "deploymentName" $name "key" $key "service" $extra) }}
*/}}
{{- define "global-chart.extraServiceName" -}}
{{- if .service.name -}}
{{- .service.name -}}
{{- else -}}
{{- include "global-chart.truncName" (list (printf "%s-%s" (include "global-chart.deploymentFullname" .) .key) 63) -}}
{{- end -}}
{{- end }}

{{/*
Default ServiceAccount name of an rbacs.roles entry, <role>-sa, used whether the
SA is created or bound. The single home of that name and its truncation.
Usage: {{ include "global-chart.rbacDefaultServiceAccountName" $role.name }}
*/}}
{{- define "global-chart.rbacDefaultServiceAccountName" -}}
{{- include "global-chart.truncName" (list (printf "%s-sa" .) 63) -}}
{{- end }}

{{/*
RoleBinding name of an rbacs.roles entry: a trailing -role is dropped, so
`foo` and `foo-role` land on the same name — validateNameCollisions catches it.
Usage: {{ include "global-chart.rbacRoleBindingName" $role.name }}
*/}}
{{- define "global-chart.rbacRoleBindingName" -}}
{{- include "global-chart.truncName" (list (printf "%s-rolebinding" (trimSuffix "-role" .)) 63) -}}
{{- end }}

{{/*
Names of the hook-prerequisite copies of a Role, a RoleBinding and a
ServiceAccount (ADR 0010, ADR 0011): the real name plus "-hook", truncated to
the real name's own limit — 253 for the Role, used verbatim and a DNS
subdomain; 63 for the RoleBinding and the ServiceAccount, the limit their real
names are truncated to. One helper per kind, each the single home of its
constant. The ServiceAccount one serves every SA the release creates, a
workload's and an rbacs.roles entry's alike. A name already at its limit
truncates back onto the real one; validateNameCollisions catches it, because a
copy sharing the real name would be deleted with it under hook-succeeded.
Usage: {{ include "global-chart.rbacRoleHookName" $role.name }}
       {{ include "global-chart.rbacRoleBindingHookName" $role.name }}
       {{ include "global-chart.serviceAccountHookName" $saName }}
*/}}
{{- define "global-chart.rbacRoleHookName" -}}
{{- include "global-chart.truncName" (list (printf "%s-hook" .) 253) -}}
{{- end }}

{{- define "global-chart.rbacRoleBindingHookName" -}}
{{- include "global-chart.truncName" (list (printf "%s-hook" (include "global-chart.rbacRoleBindingName" .)) 63) -}}
{{- end }}

{{- define "global-chart.serviceAccountHookName" -}}
{{- include "global-chart.truncName" (list (printf "%s-hook" .) 63) -}}
{{- end }}

{{/*
Name of the hook-prerequisite copy of a release secret store (ADR 0025): its
key plus "-hook", truncated to 253 like the Role copy's, a SecretStore name
being a DNS subdomain. A key at the limit truncates back onto the store;
validateNameCollisions catches it.
Usage: {{ include "global-chart.secretStoreHookName" $storeKey }}
*/}}
{{- define "global-chart.secretStoreHookName" -}}
{{- include "global-chart.truncName" (list (printf "%s-hook" .) 253) -}}
{{- end }}

{{/*
Hook-specific labels: do not include selectorLabels so hooks don't match workload/HPA selectors.
Base labels without component (used when component is added separately).
*/}}
{{- define "global-chart.hookLabels" -}}
{{- include "global-chart.mergeLabels" (dict "root" . "owned" (include "global-chart.hookOwnedLabels" .)) -}}
{{- end }}

{{- define "global-chart.hookOwnedLabels" -}}
helm.sh/chart: {{ include "global-chart.chart" . }}
{{- with .Chart.AppVersion }}
app.kubernetes.io/version: {{ . | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
{{- end }}

{{/*
Hook labels plus the component, for both hook scopes.
Params: root, and deploymentName for a workload-scope hook — omit it for a
root-level one, whose component is just "hook".
Usage: {{ include "global-chart.hookLabelsWithComponent" (dict "root" $root "deploymentName" $deployName) }}
*/}}
{{- define "global-chart.hookLabelsWithComponent" -}}
{{- include "global-chart.jobLabelsWithComponent" (dict "root" .root "deploymentName" .deploymentName "role" "hook") -}}
{{- end }}

{{/*
Labels of a CronJob's Job template and pod template, for both scopes: the hook
set with the component `<workload>-cron`, or `cron` at root scope (issue #384).
`app.kubernetes.io/name` and `app.kubernetes.io/instance` are dropped even when
global.commonLabels sets them: every workload selector requires both, and with
them the pods would match a workload whose key is `<workload>-cron` or `cron`,
taking its Service's traffic and counting toward its PDB. Never the CronJob
object's own labels, which at workload scope hold the workload's selector.
Params: root, and deploymentName for a workload-scope cronjob.
Usage: {{ include "global-chart.cronJobPodLabels" (dict "root" $root "deploymentName" $deployName) }}
*/}}
{{- define "global-chart.cronJobPodLabels" -}}
{{- $labels := include "global-chart.jobLabelsWithComponent" (dict "root" .root "deploymentName" .deploymentName "role" "cron") | fromYaml -}}
{{- toYaml (omit $labels "app.kubernetes.io/name" "app.kubernetes.io/instance") -}}
{{- end }}

{{/*
The label rule hooks and cronjob pods share: the chart's labels without the
selector labels, plus the component `<workload>-<role>`, or `<role>` at root
scope. The schema caps a workload key at 58 characters, so a role has at most 4.
Params: root · role (hook or cron) · deploymentName (workload scope only).
*/}}
{{- define "global-chart.jobLabelsWithComponent" -}}
{{- $component := .role -}}
{{- with .deploymentName }}{{- $component = printf "%s-%s" . $.role }}{{- end -}}
{{- $owned := printf "%s\napp.kubernetes.io/component: %s" (include "global-chart.hookOwnedLabels" .root) $component -}}
{{- include "global-chart.mergeLabels" (dict "root" .root "owned" $owned) -}}
{{- end }}

{{- define "global-chart.hookfullname" -}}
{{- $fullname := (include "global-chart.fullname" .) }}
{{- include "global-chart.truncName" (list (printf "%s-%s-%s" $fullname .hookname .jobname) 63) -}}
{{- end -}}

{{/*
Resource-name helpers for the job family. These concentrate the printf+trunc
rules so the resource templates (cronjob.yaml, hook.yaml) and the collision
validator (_validate-helpers.tpl) compute every name through ONE seam and can
never drift. Truncation constants live here only.
*/}}

{{/*
Root-level CronJob name. Truncated to 52 chars because Kubernetes appends an
11-char timestamp suffix to the Jobs a CronJob creates.
Usage: {{ include "global-chart.rootCronJobName" (dict "root" . "name" $name) }}
*/}}
{{- define "global-chart.rootCronJobName" -}}
{{- $fullname := include "global-chart.fullname" .root -}}
{{- include "global-chart.truncName" (list (printf "%s-%s" $fullname .name) 52) -}}
{{- end -}}

{{/*
Workload-scope CronJob name (includes workload name for uniqueness).
Truncated to 52 chars (see rootCronJobName).
Usage: {{ include "global-chart.deploymentCronJobName" (dict "root" . "deploymentName" $deployName "jobName" $name) }}
*/}}
{{- define "global-chart.deploymentCronJobName" -}}
{{- $fullname := include "global-chart.fullname" .root -}}
{{- include "global-chart.truncName" (list (printf "%s-%s-%s" $fullname .deploymentName .jobName) 52) -}}
{{- end -}}

{{/*
Workload-scope Hook Job name (includes workload name + hook type for uniqueness).
Canonical form: a single `trunc 63` over the full 4-part name. The collision
validator MUST use this exact decomposition — an earlier validator variant
truncated deploymentFullname first and re-truncated. The two only differ at a
trailing-dash truncation boundary (names K8s would reject), so the collision
verdict was never wrong for valid input; this keeps the two byte-identical.
Usage: {{ include "global-chart.deploymentHookName" (dict "root" . "deploymentName" $deployName "hookType" $hookType "jobName" $name) }}
*/}}
{{- define "global-chart.deploymentHookName" -}}
{{- $fullname := include "global-chart.fullname" .root -}}
{{- include "global-chart.truncName" (list (printf "%s-%s-%s-%s" $fullname .deploymentName .hookType .jobName) 63) -}}
{{- end -}}

{{/*
Hook-prerequisite ConfigMap name for a workload.
Usage: {{ include "global-chart.hookPrereqConfigName" (dict "deploymentFullname" $deployFullname) }}
*/}}
{{- define "global-chart.hookPrereqConfigName" -}}
{{- include "global-chart.truncName" (list (printf "%s-hook-config" .deploymentFullname) 63) -}}
{{- end -}}

{{/*
Hook-prerequisite Secret name for a workload.
Usage: {{ include "global-chart.hookPrereqSecretName" (dict "deploymentFullname" $deployFullname) }}
*/}}
{{- define "global-chart.hookPrereqSecretName" -}}
{{- include "global-chart.truncName" (list (printf "%s-hook-secret" .deploymentFullname) 63) -}}
{{- end -}}

{{/*
Mounted config file ConfigMap name.
Covers both branches of `mountedConfigFiles`: `files` and `bundles[].files`
render into one name space, so two entries sharing a `name` are a collision —
validateNameCollisions fails on it.
No trunc here: values.schema.json bounds `name` at 52 chars (63 minus
len("md-cm-file-")), the tightest of the two sides, so the derived volume name
stays a legal DNS-1123 label. Truncating instead would silently manufacture the
very collision the validator exists to catch.
Usage: {{ include "global-chart.mountedConfigMapName" (dict "deploymentFullname" $depFullname "fileName" $f.name) }}
*/}}
{{- define "global-chart.mountedConfigMapName" -}}
{{- printf "%s-md-cm-%s" .deploymentFullname .fileName -}}
{{- end -}}

{{/*
Pod volume names for the two branches of mountedConfigFiles: one ConfigMap volume
per `files` entry, named after it, and one projected volume per bundle, indexed.
Two helpers rather than one taking a kind, following hookPrereqConfigName /
hookPrereqSecretName above: the two take disjoint arguments and share no body, so
a kind parameter would only be a flag every call site passes as a literal — plus
a guard for an unreachable third value.
Usage: {{ include "global-chart.mountedFileVolumeName" (dict "fileName" $f.name) }}
       {{ include "global-chart.mountedBundleVolumeName" (dict "bundleIndex" $bi) }}
*/}}
{{- define "global-chart.mountedFileVolumeName" -}}
{{- printf "md-cm-file-%s" .fileName -}}
{{- end -}}

{{- define "global-chart.mountedBundleVolumeName" -}}
{{- printf "md-cm-bundle-%v" .bundleIndex -}}
{{- end -}}

{{/*
ExternalSecret names: the resource and the Secret it produces, for the real
ExternalSecret and for its hook-prerequisite copy (ADR 0007). Four helpers, one
per generated name, following hookPrereqConfigName / hookPrereqSecretName: every
template and the collision validator read the names from here.
The copy's names are the real ones plus "-hook". Its target is its OWN Secret,
never the real one: two ExternalSecrets owning one Secret is ErrSecretIsOwned,
and the copy's deletion would garbage-collect the live Secret with it.
No trunc: an ExternalSecret and a Secret are DNS subdomains (253 chars), and
truncating would manufacture the collisions validateNameCollisions catches.
Params: root, key (the externalSecrets map key); the target helpers also take
secret (the externalSecrets.<key> map), whose target.name overrides the default.
*/}}
{{- define "global-chart.externalSecretName" -}}
{{- printf "%s-%s" (include "global-chart.fullname" .root) .key -}}
{{- end -}}

{{- define "global-chart.externalSecretHookName" -}}
{{- printf "%s-hook" (include "global-chart.externalSecretName" .) -}}
{{- end -}}

{{- define "global-chart.externalSecretTargetName" -}}
{{- $target := default (dict) .secret.target -}}
{{- ternary $target.name (include "global-chart.externalSecretName" .) (eq (include "global-chart.isSet" (list $target "name")) "true") -}}
{{- end -}}

{{- define "global-chart.externalSecretHookTargetName" -}}
{{- printf "%s-hook" (include "global-chart.externalSecretTargetName" .) -}}
{{- end -}}

{{/*
Pod volume name for an externalSecrets entry mounted with a mountPath. Not a
public interface, like the md-cm volume names above. A volume name is a
DNS-1123 label, which an externalSecrets key need not be:
resolveExternalSecretRefs checks it, and the collisions, at render time.
Usage: {{ include "global-chart.externalSecretVolumeName" (dict "key" $key) }}
*/}}
{{- define "global-chart.externalSecretVolumeName" -}}
{{- printf "es-%s" .key -}}
{{- end -}}

{{/*
Name of a Gateway API route declared in a map (a tcpRoutes, udpRoutes or
httpRoutes entry, issues #194, #195): {fullname}-{key}, the idiom of the other
root-level named resources. Without a key, the single httpRoute's name: the
fullname itself. Truncated
at 63 like most names of the chart, so two keys can truncate onto one name:
validateNameCollisions checks it, per kind. The truncation constant lives here
only.
Usage: {{ include "global-chart.gatewayRouteName" (dict "root" . "key" $key) }}
*/}}
{{- define "global-chart.gatewayRouteName" -}}
{{- if .key -}}
{{- include "global-chart.truncName" (list (printf "%s-%s" (include "global-chart.fullname" .root) .key) 63) -}}
{{- else -}}
{{- include "global-chart.fullname" .root -}}
{{- end -}}
{{- end -}}

{{/*
Name of a networkPolicies entry's NetworkPolicy (issue #382): {fullname}-{key},
truncated at 63. A key equal to a workload's gives the name of that workload's
own NetworkPolicy: validateNameCollisions checks it.
Usage: {{ include "global-chart.networkPolicyName" (dict "root" . "key" $key) }}
*/}}
{{- define "global-chart.networkPolicyName" -}}
{{- include "global-chart.truncName" (list (printf "%s-%s" (include "global-chart.fullname" .root) .key) 63) -}}
{{- end -}}

{{/*
Name of an HTTPRoute's generated Basic Auth Secret: <route name>-basic-auth,
not truncated. A Secret name is a DNS subdomain and a route name stops at 63,
so it fits; a cut would only manufacture collisions between long route names.
All Secret sources still meet in validateNameCollisions. The SecurityPolicy
uses the route's own name, so HTTPRoute name uniqueness also covers its policies.
Usage: {{ include "global-chart.httpRouteBasicAuthSecretName" $entry.name }}
*/}}
{{- define "global-chart.httpRouteBasicAuthSecretName" -}}
{{- printf "%s-basic-auth" . -}}
{{- end -}}
