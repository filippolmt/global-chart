{{/*
ServiceAccount resolution, one resolver per scope family (issue #126).

Every ServiceAccount the chart renders or binds is resolved here, as a JSON
object {create, name, automount, annotations} that callers read through
`include ... | fromJson`. Templates never read `serviceAccount.*` from values
themselves. The defaults of a declared serviceAccount map — `create` true,
`automount` true, "" meaning the scope's default name — live in
resolveServiceAccount alone; three copies of them used to drift apart one at a
time.

- deploymentServiceAccount: a workload's SA. Also read by every workload-scope
  job that inherits it, and by its hook-prerequisite copy (ADR 0011).
- rbacServiceAccount: the SA of an rbacs.roles entry. rbacServiceAccounts folds
  every entry's into one map by SA name, the input of the rbacs.roles
  hook-prerequisite copy (ADR 0010), which hookRbacCopy matches a hook against.
- The hook-prerequisite copy of a SA the release creates (ADR 0010, ADR 0011):
  releaseServiceAccounts scans every SA the release creates,
  releaseCreatesServiceAccount says whether it creates one,
  serviceAccountCopyName is the SA a copy binds, hookReadsServiceAccountCopy
  decides whether a hook runs as the copy, and hookServiceAccountName is the SA
  a hook's pod runs as, the copy's included.
- secretStoreServiceAccount: the SA a release secret store authenticates as
  (ADR 0025). Its name is required and never generated: the IAM binding is
  keyed on it.
- jobServiceAccount: a hook or cronjob, both scopes. Its `create` and name keep
  their own chain: `create` defaults to "only when nothing else names a SA", not
  true. Its `automount` and annotations first fall back to the job-level
  automountServiceAccountToken / serviceAccountAnnotations, then to the shared
  defaults above. It takes the parent workload's SA from
  deploymentServiceAccount. It is also the one resolver that validates: a job
  naming its SA twice, with different names, fails here (issue #133). The check
  sits in the resolver, not in _validate-helpers.tpl, because every render path
  of a job — hook.yaml, cronjob.yaml and the validator — goes through it, so no
  path can use the contradictory values before the check has run. Same reason
  jobImageSource owns its fromWorkload fail.
The names these default to come from the naming helpers in _helpers.tpl.
renderServiceAccount renders the manifest of every SA the chart creates, the
hook copies included.
*/}}

{{/*
The shared defaults of a declared serviceAccount map.
Params: sa (the values map, may be nil) · defaultName (the name when the SA is
created) · nameIfBound (optional: the name when it is not created, i.e. an
existing SA is bound; "" means none is named).
An explicit, non-empty sa.name wins over both.
*/}}
{{- define "global-chart.resolveServiceAccount" -}}
{{- $sa := default (dict) .sa -}}
{{- /* A null create or automount is unset: the default applies (isSet) */ -}}
{{- $create := ternary $sa.create true (eq (include "global-chart.isSet" (list $sa "create")) "true") -}}
{{- $name := default (ternary .defaultName (default "" .nameIfBound) $create) $sa.name -}}
{{- dict "create" $create "name" $name "automount" (ternary $sa.automount true (eq (include "global-chart.isSet" (list $sa "automount")) "true")) "annotations" $sa.annotations | toJson -}}
{{- end }}

{{/*
A workload's ServiceAccount. Created by default, as <deploymentFullname>; with
create: false and no name, name is "": no SA is named. The workload then runs
as "default", which workload.yaml renders, and a workload-scope job creates
its own SA instead of inheriting one. The resolver cannot return "default"
itself: a job would then inherit it as if the workload had named it, and an
explicit `name: default` must stay inheritable.
Usage: {{ include "global-chart.deploymentServiceAccount" (dict "root" . "deploymentName" $name "deployment" $deploy) | fromJson }}
*/}}
{{- define "global-chart.deploymentServiceAccount" -}}
{{- $defaultName := include "global-chart.deploymentFullname" (dict "root" .root "deploymentName" .deploymentName) -}}
{{- include "global-chart.resolveServiceAccount" (dict "sa" .deployment.serviceAccount "defaultName" $defaultName) -}}
{{- end }}

{{/*
ServiceAccount of an rbacs.roles entry; {} when the entry declares none.
Presence is isSet, never truthiness: `serviceAccount: {}` declares an SA with
every default, as it does for a workload (issue #124), and a null is the key
left out (issue #303). <role>-sa is the name
whether the SA is created or bound.
Usage: {{ include "global-chart.rbacServiceAccount" $role | fromJson }}
*/}}
{{- define "global-chart.rbacServiceAccount" -}}
{{- if eq (include "global-chart.isSet" (list . "serviceAccount")) "true" -}}
{{- $defaultName := include "global-chart.rbacDefaultServiceAccountName" .name -}}
{{- include "global-chart.resolveServiceAccount" (dict "sa" .serviceAccount "defaultName" $defaultName "nameIfBound" $defaultName) -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end }}

{{/*
ServiceAccount of a secretStores entry (ADR 0025): serviceAccount.name
verbatim, created unless create is false. The name has no default, so a
missing one fails naming it.
Usage: {{ include "global-chart.secretStoreServiceAccount" (dict "key" $name "store" $store) | fromJson }}
*/}}
{{- define "global-chart.secretStoreServiceAccount" -}}
{{- $sa := default (dict) .store.serviceAccount -}}
{{- $_ := required (printf "secretStores.%s.serviceAccount.name: mandatory" .key) $sa.name -}}
{{- include "global-chart.resolveServiceAccount" (dict "sa" $sa "defaultName" "") -}}
{{- end }}

{{/*
ServiceAccount of a hook or cronjob, both scopes: the SA resolver for every job.

Accepts a dict with:
  root         - top-level chart context
  job          - the cronjob/hook command map
  deploy       - the parent workload map; nil/absent for root-level jobs, which
                 are simply the "no workload SA applies" case
  deployName   - the workload key (unused when deploy is nil)
  jobFullname  - the job's own resource name (fallback when a SA is created)
  errCtx       - values path of the job, from jobValuesPath (_job-helpers.tpl),
                 for the fail message below (required). Every call site passes
                 it, built by that one helper, so whichever renders first names
                 the job the same way

Resolution:
  name:   explicit (serviceAccountName | serviceAccount.name) > workload SA > jobFullname.
          Empty when serviceAccount.create is false and nothing names a SA: callers
          then omit serviceAccountName and the pod runs as the namespace default.
          The two explicit fields are one name written in two places: both set,
          non-empty and different is a render-time `fail` naming the job and both
          values (issue #133) — before it, serviceAccountName won in silence and a
          created SA carried serviceAccount's annotations under the other name.
          The same name in both stays accepted; "" counts as unset, as in the
          coalesce that reads them. JSON Schema cannot compare two fields, hence
          a template fail (fixture in tests/bad-values/fail/)
  create: true only when no explicit/deployment SA applies, unless serviceAccount.create overrides
  automount: serviceAccount.automount > job automountServiceAccountToken (default true)
  annotations: SA-map annotations > job.serviceAccountAnnotations
*/}}
{{- define "global-chart.jobServiceAccount" -}}
{{- $root := .root -}}
{{- $job := .job -}}
{{- $deploy := default (dict) .deploy -}}
{{- $deployName := .deployName -}}
{{- $jobFullname := .jobFullname -}}
{{- $errCtx := required "jobServiceAccount: errCtx is required (build it with jobValuesPath)" .errCtx -}}
{{- $jobSAMap := (and (hasKey $job "serviceAccount") (kindIs "map" $job.serviceAccount)) | ternary $job.serviceAccount (dict) -}}
{{- if and $job.serviceAccountName $jobSAMap.name (ne (toString $job.serviceAccountName) (toString $jobSAMap.name)) -}}
  {{- fail (printf "%s: names its ServiceAccount twice, with different names: serviceAccountName %q and serviceAccount.name %q. Keep only one of the two fields (or set the same name in both)." $errCtx (toString $job.serviceAccountName) (toString $jobSAMap.name)) -}}
{{- end -}}
{{- $jobSAExplicitName := coalesce $job.serviceAccountName $jobSAMap.name -}}
{{- /* The workload's SA name, created or referenced-existing; "" when it
       names none, and always "" at root level */ -}}
{{- $deploymentSAName := "" -}}
{{- if include "global-chart.isNonEmptyEntry" $deploy -}}
  {{- $deploymentSAName = (include "global-chart.deploymentServiceAccount" (dict "root" $root "deploymentName" $deployName "deployment" $deploy) | fromJson).name -}}
{{- end -}}
{{- $saName := "" -}}
{{- $saCreate := false -}}
{{- if $jobSAExplicitName -}}
  {{- $saName = $jobSAExplicitName -}}
{{- else if $deploymentSAName -}}
  {{- $saName = $deploymentSAName -}}
{{- else -}}
  {{- $saName = $jobFullname -}}
  {{- $saCreate = true -}}
{{- end -}}
{{- /* Override saCreate if explicitly set in job */ -}}
{{- if eq (include "global-chart.isSet" (list $jobSAMap "create")) "true" -}}
  {{- $saCreate = $jobSAMap.create -}}
  {{- if $saCreate -}}
    {{- /* Creating one: under the explicit name when given, else the job's own */ -}}
    {{- $saName = default $jobFullname $jobSAExplicitName -}}
  {{- else if and (not $jobSAExplicitName) (not $deploymentSAName) -}}
    {{- /* Told not to create a SA and given no name to bind: leave the pod on the
           namespace default rather than point it at a SA nothing creates */ -}}
    {{- $saName = "" -}}
  {{- end -}}
{{- end -}}
{{- /* automount and annotations fall back to the job-level fields, then to the
       defaults every scope shares: fold the fallback into a copy of the map and
       let resolveServiceAccount apply them */ -}}
{{- $effective := deepCopy $jobSAMap -}}
{{- if and (ne (include "global-chart.isSet" (list $effective "automount")) "true") (eq (include "global-chart.isSet" (list $job "automountServiceAccountToken")) "true") -}}
  {{- $_ := set $effective "automount" $job.automountServiceAccountToken -}}
{{- end -}}
{{- if ne (include "global-chart.isSet" (list $effective "annotations")) "true" -}}
  {{- $_ := set $effective "annotations" $job.serviceAccountAnnotations -}}
{{- end -}}
{{- $shared := include "global-chart.resolveServiceAccount" (dict "sa" $effective "defaultName" "") | fromJson -}}
{{- $saAutomount := $shared.automount -}}
{{- $saAnnotations := $shared.annotations -}}
{{- dict "name" $saName "create" $saCreate "automount" $saAutomount "annotations" $saAnnotations | toJson -}}
{{- end -}}

{{/*
The ServiceAccounts of the rbacs.roles entries, by name: the one scan of the
entries that the rbacs.roles hook-prerequisite copy (ADR 0010) reads.
Returns JSON: SA name -> {roles}: in values order, every entry whose SA it is.
An entry declaring no SA is absent: nothing binds it, so no hook can match it.
Usage: {{ $rbacSAs := include "global-chart.rbacServiceAccounts" $root | fromJson }}
*/}}
{{- define "global-chart.rbacServiceAccounts" -}}
{{- $out := dict -}}
{{- range $role := (default (dict) .Values.rbacs).roles -}}
  {{- $sa := include "global-chart.rbacServiceAccount" $role | fromJson -}}
  {{- if and (include "global-chart.isNamedEntry" $role) $sa.name -}}
    {{- $entry := default (dict "roles" (list)) (index $out $sa.name) -}}
    {{- $_ := set $out $sa.name (dict "roles" (append $entry.roles $role.name)) -}}
  {{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
Every ServiceAccount the release itself creates, by name: the one scan behind
the hook-prerequisite copy of a SA (ADR 0010, ADR 0011). Such a SA is a normal
resource, absent during the phases hookReadsPrereqCopy names, so a hook bound
to it runs as its copy. The sources are an enabled workload, an rbacs.roles
entry, a cronjob of either scope that creates its own SA, and a release secret
store (ADR 0025), whose copy authenticates as the SA's copy. A hook's own SA is
not one: it is itself a hook resource, in place before its Job.
Returns JSON: SA name -> {automount, annotations, owner, deploymentName} —
what the copy carries, the values path validateNameCollisions blames, and the
workload whose component label the copy takes ("" when none). Two sources
creating one name is validateNameCollisions' failure, so a name has one entry.
Usage: {{ $releaseSAs := include "global-chart.releaseServiceAccounts" $root | fromJson }}
*/}}
{{- define "global-chart.releaseServiceAccounts" -}}
{{- $root := . -}}
{{- $out := dict -}}
{{- range $deployName, $deploy := $root.Values.workloads -}}
  {{- if eq (include "global-chart.deploymentEnabled" $deploy) "true" -}}
    {{- $sa := include "global-chart.deploymentServiceAccount" (dict "root" $root "deploymentName" $deployName "deployment" $deploy) | fromJson -}}
    {{- if $sa.create -}}
      {{- $_ := set $out $sa.name (dict "automount" $sa.automount "annotations" $sa.annotations "owner" (include "global-chart.deploymentValuesPath" $deployName) "deploymentName" $deployName) -}}
    {{- end -}}
    {{- range $jobName, $job := $deploy.cronJobs -}}
      {{- if include "global-chart.isNonEmptyEntry" $job -}}
        {{- $errCtx := include "global-chart.jobValuesPath" (dict "kind" "cronjob" "deploymentName" $deployName "jobName" $jobName) -}}
        {{- $jobSA := include "global-chart.jobServiceAccount" (dict "root" $root "job" $job "deploy" $deploy "deployName" $deployName "jobFullname" (include "global-chart.deploymentCronJobName" (dict "root" $root "deploymentName" $deployName "jobName" $jobName)) "errCtx" $errCtx) | fromJson -}}
        {{- if $jobSA.create -}}
          {{- $_ := set $out $jobSA.name (dict "automount" $jobSA.automount "annotations" $jobSA.annotations "owner" $errCtx "deploymentName" $deployName) -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- range $jobName, $job := $root.Values.cronJobs -}}
  {{- if include "global-chart.isNonEmptyEntry" $job -}}
    {{- $errCtx := include "global-chart.jobValuesPath" (dict "kind" "cronjob" "jobName" $jobName) -}}
    {{- $jobSA := include "global-chart.jobServiceAccount" (dict "root" $root "job" $job "jobFullname" (include "global-chart.rootCronJobName" (dict "root" $root "name" $jobName)) "errCtx" $errCtx) | fromJson -}}
    {{- if $jobSA.create -}}
      {{- $_ := set $out $jobSA.name (dict "automount" $jobSA.automount "annotations" $jobSA.annotations "owner" $errCtx "deploymentName" "") -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- range $i, $role := (default (dict) $root.Values.rbacs).roles -}}
  {{- $sa := include "global-chart.rbacServiceAccount" $role | fromJson -}}
  {{- if and (include "global-chart.isNamedEntry" $role) $sa.create -}}
    {{- $_ := set $out $sa.name (dict "automount" $sa.automount "annotations" $sa.annotations "owner" (printf "rbacs.roles[%d] ('%s')" $i $role.name) "deploymentName" "") -}}
  {{- end -}}
{{- end -}}
{{- range $key, $store := $root.Values.secretStores -}}
  {{- if include "global-chart.isNonEmptyEntry" $store -}}
    {{- $sa := include "global-chart.secretStoreServiceAccount" (dict "key" $key "store" $store) | fromJson -}}
    {{- if $sa.create -}}
      {{- $_ := set $out $sa.name (dict "automount" $sa.automount "annotations" $sa.annotations "owner" (printf "secretStores.%s.serviceAccount" $key) "deploymentName" "") -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
Whether the release itself creates a ServiceAccount under `name`: "true" when
releaseServiceAccounts holds it, else "". The ONE answer, whoever creates the
SA: a workload's SA bound by an rbacs.roles entry with create: false is
created by the release all the same, and the Role copy and the pod must bind
the same copy.
Params: root · name.
Usage: {{ include "global-chart.releaseCreatesServiceAccount" (dict "root" $root "name" $name) }}
*/}}
{{- define "global-chart.releaseCreatesServiceAccount" -}}
{{- if hasKey (include "global-chart.releaseServiceAccounts" .root | fromJson) .name -}}true{{- end -}}
{{- end -}}

{{/*
The ServiceAccount a hook-prerequisite copy binds, and the one a hook reading it
runs as: <sa>-hook when the release creates that SA (releaseCreatesServiceAccount)
— the real one is a normal resource, absent during the phases the copy serves,
so a copy of it is created alongside — else the SA itself, which exists outside
the release. Single home of that choice, for rbac.yaml (the RoleBinding copy's
subject), hook.yaml (the SA copy's name), hookServiceAccountName (the pod) and
validateNameCollisions.
The copy has its own name, never the real one: under Argo CD a pre-install hook
runs on every sync, and a same-name copy deleted by hook-succeeded would take
the live SA with it (issue #141). The cost: an identity keyed on the SA name
(Workload Identity, IRSA) does not reach the copy; bind an existing SA to keep
it.
Params: root · name (a SA name).
Usage: {{ include "global-chart.serviceAccountCopyName" (dict "root" $root "name" $name) }}
*/}}
{{- define "global-chart.serviceAccountCopyName" -}}
{{- ternary (include "global-chart.serviceAccountHookName" .name) .name (eq (include "global-chart.releaseCreatesServiceAccount" .) "true") -}}
{{- end -}}

{{/*
The condition every SA-side copy match starts from: the hook's phase is one
hookReadsPrereqCopy names, and its resolved SA is bound, not created by the
hook itself (create: false), and named. "true" or "". hookReadsServiceAccountCopy
and hookRbacCopy each add what the SA has to be.
Params: hookType · sa (the hook's jobServiceAccount result).
*/}}
{{- define "global-chart.hookBindsInCopyPhase" -}}
{{- if and (eq (include "global-chart.hookReadsPrereqCopy" .hookType) "true") (not .sa.create) .sa.name -}}true{{- end -}}
{{- end -}}

{{/*
Whether a hook runs as the hook-prerequisite copy of its ServiceAccount: "true"
or "". The ONE match: serviceAccountHookConsumers (which decides which SAs
are copied) and hookServiceAccountName (which points the pod at
the copy) both ask here, so a hook can never run as a copy that was not
rendered. It does when hookBindsInCopyPhase holds and the release creates that
SA (releaseCreatesServiceAccount).
The SA is compared by resolved name, so a hook inheriting its workload's SA
and a root-level hook naming it match alike (ADR 0011).
Params: root · hookType · sa (the hook's jobServiceAccount result).
*/}}
{{- define "global-chart.hookReadsServiceAccountCopy" -}}
{{- if eq (include "global-chart.hookBindsInCopyPhase" .) "true" -}}
{{- include "global-chart.releaseCreatesServiceAccount" (dict "root" .root "name" .sa.name) -}}
{{- end -}}
{{- end -}}

{{/*
The rbacs.roles hook-prerequisite copies a hook reads (ADR 0010), or {} when it
reads none. The ONE match for the Role copies: rbacHookConsumers (which emits
them) asks here. Which SA the pod runs as is hookServiceAccountName's answer.
A hook reads the copy when hookBindsInCopyPhase holds and its SA's name is the
SA of at least one rbacs.roles entry, whether the entry creates it or binds an
existing one.
The SA is compared by resolved name, so a hook inheriting its workload's SA
matches a role binding that SA, in either scope.
Returns JSON: {roles} — every entry whose copy it reads.
Params: root · hookType · sa (the hook's jobServiceAccount result).
Usage: {{ $copy := include "global-chart.hookRbacCopy" (dict "root" $root "hookType" $hookType "sa" $sa) | fromJson }}
*/}}
{{- define "global-chart.hookRbacCopy" -}}
{{- $sa := .sa -}}
{{- $out := dict -}}
{{- if eq (include "global-chart.hookBindsInCopyPhase" .) "true" -}}
  {{- with index (include "global-chart.rbacServiceAccounts" .root | fromJson) $sa.name -}}
    {{- $out = dict "roles" .roles -}}
  {{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The ServiceAccount a hook's pod runs as: the copy of its resolved SA when it
reads one (hookReadsServiceAccountCopy), else that SA. hook.yaml calls it once
per scope, so neither scope can forget the redirect.
Params: root · hookType · sa (the hook's jobServiceAccount result).
Usage: {{ $saName := include "global-chart.hookServiceAccountName" (dict "root" $root "hookType" $hookType "sa" $sa) }}
*/}}
{{- define "global-chart.hookServiceAccountName" -}}
{{- ternary (include "global-chart.serviceAccountCopyName" (dict "root" .root "name" .sa.name)) .sa.name (eq (include "global-chart.hookReadsServiceAccountCopy" .) "true") -}}
{{- end -}}

{{/*
The manifest of a ServiceAccount the chart creates, and of its hook copies: the
one body every template renders it from — serviceaccount.yaml, rbac.yaml,
cronjob.yaml, secretstore.yaml and hook.yaml. The copies used to be written
inline, five times over, and drifted: the store's SA once rendered without
automountServiceAccountToken. The caller keeps the `---`, its own labels and,
for a hook resource, the hook annotations, which come from the role table
(hookAnnotations), never from here.
Params: root · name · sa (a resolver's result, or a releaseServiceAccounts
entry: automount, annotations) · labels (rendered) · hookAnnotations (optional,
rendered by hookAnnotations; set, the annotations block always renders).
Usage: {{ include "global-chart.renderServiceAccount" (dict "root" $root "name" $name "sa" $sa "labels" (include "global-chart.labels" $root)) }}
*/}}
{{- define "global-chart.renderServiceAccount" -}}
{{- $root := .root -}}
{{- $annotations := list (include "global-chart.renderAnnotations" (dict "root" $root "own" .sa.annotations)) (default "" .hookAnnotations) | compact | join "\n" -}}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .name | quote }}
  namespace: {{ $root.Release.Namespace | quote }}
  labels:
    {{- .labels | nindent 4 }}
  {{- with $annotations }}
  annotations:
    {{- . | nindent 4 }}
  {{- end }}
automountServiceAccountToken: {{ .sa.automount }}
{{- end -}}
