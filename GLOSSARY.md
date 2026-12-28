# Global-chart

Reusable Helm chart providing multi-workload Kubernetes building blocks. This file is only a glossary: no implementation details and no design decisions (those live in `docs/adr/`).

## Language

**Vendor-neutral**:
The property that no third-party operator or CRD is *required* to use the chart. Vendor-specific resources are allowed as long as they are opt-in and guarded by a capability check that fails the render when the CRD is not registered. It does not mean "core Kubernetes APIs only": the chart already renders KEDA and External Secrets resources under these conditions. An annotation aimed at an external controller is not a resource and has no CRD to check: it is allowed as long as it is opt-in, and without the controller it stays inert. It breaks nothing, but it does nothing either, and the chart cannot tell.
_Avoid_: vendor-agnostic, portable, neutral

**Workload**:
A component of the release that runs as a set of long-lived pods, with its own Service, ServiceAccount, configuration and scaling. Its kind says how those pods relate to each other: interchangeable (a Deployment), each with a stable identity and storage of its own that outlive the pod (a StatefulSet), or one per node (a DaemonSet). The kind changes how the pods are created and replaced, never what the rest of the release sees: jobs, routes and validation treat every workload the same way. Changing a workload's kind is not an edit but a replacement: the old pods go and the new ones start from nothing.
_Avoid_: deployment (for a workload of any kind), app, component, service

**Root scope / workload scope**:
The two places where a CronJob or a hook can be declared. In the *root scope* the Job is standalone: it inherits nothing and references explicitly what it needs. In the *workload scope* the Job belongs to a workload and inherits its image, configuration, ServiceAccount and placement on the cluster, unless overridden. Placement is where and with which precedence the pod is scheduled: the nodes it may occupy and the priority with which it competes for them with other pods. The scope says where the values come from, never which rule interprets them: a rule whose outcome changes with the scope is a defect, not a feature.
_Avoid_: deployment scope, top-level, standalone (for the root scope, when the contrast is with the workload scope), nested

**Hook role**:
What a resource is within Helm's hook sequence: the Job to run, the ServiceAccount that runs it, or a hook prerequisite copy. It is an axis orthogonal to the scope: the scope says where the values come from, the role says when the resource must exist relative to the others.
_Avoid_: hook type (that is `helm.sh/hook`, i.e. the phase: pre-install, post-upgrade…), category, kind

**Hook prerequisite copy**:
A hook-annotated duplicate of a resource that a hook's Job must find already in place. It exists because Helm creates the normal resources only after the hooks, so the original is not there yet when the Job is scheduled. It lives only for the duration of the hook phase, whether the phase succeeds or fails: a copy that survives a failed attempt is what the next attempt collides with. The copy's content is that of the real resource. The copy differs only in its metadata, in naming the copy of any resource it references that is itself copied, and, when the resource produces another one, in the name of what it produces and in owning it: what the Job must find is the produced resource, and the data it resolves stay the same. Owning it is what makes it disappear together with the copy: a copy that writes into something another resource owns, or that leaves it behind, is no longer just a copy. A copy whose content diverges from the original is not a copy. It is a second resource, and the divergence does not show, because no manifest becomes invalid.
A copy never carries the real resource's name: it exists in every phase where the real resource might be missing, and in at least one of those phases the real resource is already there. A tool that reruns the hooks on every sync would overwrite it and then delete it. The price is the identity bound to the name: a Job that runs as the copy of a release-created ServiceAccount does not inherit its external identity.
_Avoid_: temporary copy, shadow resource, support resource

**Copy-reading hook**:
A hook whose phase can run while the release's normal resources are missing, so it reads the hook prerequisite copies instead of the originals: every `pre-*` phase but `pre-delete`, and `post-delete`. Every other hook reads the originals. What a values author writes verbatim in a hook, such as an init container naming a Secret, is not rewritten and reads the original.
_Avoid_: pre-* hook (`pre-delete` reads the originals, and `post-delete` the copies)

**Release-created ServiceAccount**:
A ServiceAccount that the chart itself creates, for a workload, for a role entry or for a release secret store, as opposed to one the chart merely binds because it already exists outside the release. The distinction decides whether a hook that must find it before the normal resources runs as the copy or as the original: a release-created ServiceAccount is copied, an external one is used as is. Who creates it does not change the answer: the same question has one answer for every hook, in both scopes.
_Avoid_: managed SA, chart SA, internal SA

**Release secret store**:
A namespaced External Secrets store that the chart itself creates, together with the ServiceAccount it authenticates as, as opposed to a store an ExternalSecret names that exists outside the release. It belongs to one namespace and one release; a store shared across namespaces is never a release secret store.
_Avoid_: chart store, managed store, secret backend

**Primary port**:
The port a workload's Service exposes when no other is declared. It is the only one with defaults of its own: number, name, protocol and target port exist even when nobody writes them, while every extra port must be declared in full. A default that holds for the primary port does not automatically hold for an extra port, nor for the port of a Service the chart does not create.
_Avoid_: default port, first port, http port

**Extra Service**:
A Service a workload declares beside its own, over the same pods but with ports, a type and annotations of its own. It exists so that one port can be exposed differently from the others: a protocol that must see the client's address goes straight to the pod while HTTP stays behind the Gateway. It has no primary port, because nothing about it is implied: it exposes what it declares and nothing else. Its name follows the workload's unless it is fixed, and a fixed name belongs to the namespace, not to the release: two releases that fix the same one are in conflict, and neither can tell. It is not a backend: ingresses and routes reach a workload through its own Service.
_Avoid_: additional Service, secondary Service, second Service

**HTTP routing layer**:
The resources through which HTTP traffic reaches the workloads: the Ingress, the Gateway's HTTP routes, or both. When both carry a hostname, the infrastructure (DNS) decides which one gets its traffic, not the chart. L4 routes are not part of it.
_Avoid_: routing layer (without "HTTP"), ingress layer, exposure layer

**L4 route**:
A Gateway route that forwards a TCP or UDP port to a Service without interpreting its application protocol: no hostname, no path, no header to decide on. It exists for protocols that are not HTTP. A release can have as many as it needs, even on different Gateways, and they coexist with the HTTP routing layer because they serve different ports. An L4 route forwards only to a port of the same protocol: a TCP route to a UDP port is not an unusual configuration but an error, because Kubernetes accepts it and the traffic never arrives.
_Avoid_: TCP ingress, stream route, non-HTTP route

**Replica owner**:
What decides how many pods a workload runs: the workload itself, with the fixed number it declares, or an autoscaler, either the one the chart renders or the one KEDA derives for itself. The owner is always exactly one. The workload gives up the number only to an autoscaler that really exists and has something to measure: a configuration where the workload gives up the number without anyone taking it is not a reasonable default but an error, because Kubernetes fills the gap with a single pod and nobody reports it. Likewise, two autoscalers on the same workload are not redundancy but two owners. A workload whose pod count follows the nodes, not a number, has no replica owner: there is nothing to give up.
_Avoid_: who scales, replica manager

**Mounted config file**:
A configuration file whose content lives in the values and that the chart materialises in a dedicated ConfigMap, mounted in the workload's pods. It describes the *workload's runtime*: it is neither release configuration nor shared material, and for this reason no job of the workload scope inherits it. A migration hook is not that runtime. The two forms in which it is declared (a single file with its target path, or a bundle mounted as a directory) are ways of mounting it, not different things: they share one namespace, and two entries with the same name are a collision, not two files.
_Avoid_: mounted file, config file, configuration volume

**Watched source**:
A configuration source that the chart renders and that a workload's pods read, whose change must replace the pods. The boundary is what the chart sees: a source the chart only references by name, or a value that lives in an external store, is not watched, and changing it replaces nothing. Something outside the chart is needed. A source rendered but not watched is a defect: the resource changes, the pods do not, and the release's hooks, which read the freshly created copy, run with a configuration different from the pods'. Watching a source says that the pods are replaced, not that the new pods already read the new content: when an operator produces the resource, the pods can start before the operator has updated it. The chart can hand a source it does not see to an external controller, telling it which resources to watch, but handed over does not mean watched: the chart does not know whether the controller exists or whether it reacts.
_Avoid_: checksum, rollout trigger, config watch

**Naming key**:
A key of a values map, a field that identifies a list entry, or a name override (`nameOverride`, `fullnameOverride`) that becomes part of the name of something Kubernetes or Helm validate: a resource, a container, a label, a hook's type. Its constraint is the set of what the tightest place it lands in accepts, not a stricter uniform rule: only what could never be applied is rejected. The constraint is the same in both scopes, even when one of them truncates and the other does not, and it does not depend on what sits next to it in the values: adding a hook must not invalidate a key that was valid before. A name override is an exception only in appearance: it names the whole release, not a resource, so its tightest place is what the release actually renders, and a value that is valid as a name but not as a label is rejected only when the release renders something that uses it as a label. The neighbour does not change the constraint: it changes what the value names.
A name given as a value, such as `serviceAccount.name` or a port name, is not one (ADR 0008).
_Avoid_: map name, id, map key (when the key that generates names is meant)

**Common annotation**:
An annotation that applies to every resource the chart creates, as opposed to the per-resource annotation that specialises only one of them. The two are not alternatives: when both name the same key, the per-resource value is the one that counts, always and regardless of the order in which the two sources are emitted. A resource that exposes them as separate keys rather than as one value is not applying a precedence. It is deferring the choice to whoever reads the manifest, and the reader is not always the same.
_Avoid_: global annotation, default annotation, annotation merge

**Environment source**:
One of the blocks from which a container receives environment variables in bulk, as opposed to a single variable declared by name. A container's sources are ordered and the last one wins on a shared key, so the order is a domain rule, not a rendering detail. A workload and the jobs that come with it do not order them by the same criterion, and the difference is intended. The workload orders **by type**: first every non-secret source, then every secret one, so that a secret always beats a plaintext configuration. A job orders **by proximity**: first what it receives from the workload, then what it declares itself, so that the nearest declarer wins. The two criteria cannot be reconciled because they do not count the same levels: the job has one more, its own, and ordering it by type would make it lose to a source that is not its own. The difference shows only on a key present in both a secret and a non-secret source: elsewhere the two orders give the same environment.
_Avoid_: envFrom inheritance, env precedence, environment merge

**Rewritten Secret**:
A Secret whose data an ExternalSecret reduces to its own, deleting everything it did not write. It does so on every refresh, whether it owns the Secret or not. What counts is what the ExternalSecret does to the data, not who owns the Secret. A rewritten Secret cannot also be a Secret the chart renders: the two writers erase each other on every upgrade and every refresh, and neither notices. An ExternalSecret that adds its own keys and leaves the others in place does not rewrite the Secret, so it can write into a chart Secret.
_Avoid_: owned target, adopted Secret, ownership conflict

**Passthrough surface**:
A values node that the chart hands to a manifest as is, whose shape belongs to Kubernetes or to an operator and not to the chart. It is not fully opaque: the chart can read some of its fields for its own rules, and those fields are the chart's. It declares them and answers for them like any other value. The rest is not the chart's: only the owner of the shape knows what to expect there, and the shape changes at its owner's pace, not the chart's.
_Avoid_: free field, raw section, blob, pass-through (with the hyphen), passthrough map

**Backstop guard**:
A chart check that rejects a value the schema already rejects, and that therefore never fires under normal conditions. It is not dead code: when the installer skips schema validation (the way out foreseen for when Kubernetes adds a field before the chart knows it), it is the only protection left, and its message is the only one the user sees. A backstop guard is worth as much as its test: if no test makes it fire, nobody knows whether it still works. A guard that could never fire even without the schema, because the condition is excluded elsewhere in the chart, is dead code instead.
_Avoid_: dead guard, redundant guard, duplicate check

**Empty entry**:
An entry of a values map of named resources (a workload, an extra Service, a hook, a CronJob, an ExternalSecret, a TriggerAuthentication) that says nothing: null, `{}`, or with every key null. It renders nothing, as the entry left out does, but it is not the entry left out: whatever references it fails, naming it as empty, where a reference to an entry left out names something that does not exist. A key whose value is itself an empty map is not null, so an entry holding one is not empty. `networkPolicies` is the exception: there only null is empty, and `{}` or an entry of nulls fails for want of its required keys, because a policy that renders nothing leaves open the pods it was meant to close.
_Avoid_: null entry, blank entry, entry of nulls (for the concept, not one of its forms)

**Removed key**:
A key or format the chart read until a major release took it away. For that one major the chart still recognises it, only to reject it with a message naming what replaced it; from the next major on it is an unknown key like any other. Before that it is deprecated: it still works, and the chart warns and names the replacement.
_Avoid_: dropped key, obsolete key

**Values author**:
Whoever writes a release's values without knowing the chart's internal rules, typically assisted by an LLM. The chart guides them only through what it rejects and what it describes: an error that does not name the path, or a field without a description, does not exist for them. A field where the chart accepts anything is, for them, the place to move what is rejected elsewhere.
_Avoid_: user, consumer, developer (when whoever writes the values is meant)
