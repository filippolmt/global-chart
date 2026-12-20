# Caching the hook-prerequisite consumer scans

The chart does not share the results of the hook-prerequisite consumer scans
(`externalSecretHookConsumers`, `secretStoreHookConsumers`,
`rbacHookConsumers`, `serviceAccountHookConsumers` and the scans in
`validateNameCollisions`) between their callers. Each caller computes the scan
it needs, and a scan that builds on another one calls it again.

## Why this is out of scope

The scans are pure functions of `.Values`: two computations cannot give
different answers, so repeating one is a render-cost question, not a
correctness one. That cost is not measurable at the sizes the chart is used
at. Measured with a local `helm template` (December 2026, #369):

| Values | Render time |
|---|---|
| Any `TEST_CASES` scenario | ~0.04 s |
| All 36 `TEST_CASES` scenarios | 1.33 s in total |
| 10 hooks × 10 ExternalSecrets, all through a release secret store | 0.06 s |
| 40 × 40 | 0.51 s |
| 80 × 80 (326 documents) | 2.27 s |

Sharing the results has a real cost:

- Helm renders every template file in its own scope, so nothing is shared
  across files: "once per render" can only mean once per template file, and
  `validate.yaml`, `hook.yaml`, `externalsecret.yaml`, `secretstore.yaml` and
  `rbac.yaml` each still compute their own.
- Inside a file the only sharing mechanism is an accumulator dict filled in
  place by an `include`, which must be read only after the include returns.
  `serviceAccountHookConsumers` already has one (`storeSAs`, #364) and its
  header has to warn about it; spreading the pattern to every scan multiplies
  that hazard across the hook domain (invariant 4 in `CLAUDE.md`).

`hook.yaml`'s single computation of `secretStoreServiceAccountConsumers`
(#364) stays: there the second computation had a second reader in the same
file.

Reconsider if a real values file renders measurably slowly and a profile shows
the repeated scans are the cause.

## Prior requests

- #369: "refactor(hooks): compute the hook-prerequisite consumer scans once per render"
