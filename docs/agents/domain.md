# Domain docs

Single context: `GLOSSARY.md` and `docs/adr/` at the repository root.

## Before exploring, read these

- **`GLOSSARY.md`**: the domain terms. Write a new or sharpened term here, in its format (definition, then an `_Avoid_` line).
- **`docs/adr/`**: the ADRs that touch the area you are about to work in. They are numbered `NNNN-<slug>.md` and linked from `CHANGELOG.md`.

## Use the glossary's vocabulary

When your output names a domain concept (an issue title, a refactor proposal, a hypothesis, a test name, a comment), use the term as `GLOSSARY.md` defines it, in italics, by its exact name. Its `_Avoid_` line lists the synonyms to leave out.

A concept you need that the glossary lacks is a signal: either you are inventing language the project does not use (reconsider), or there is a real gap (note it for `/domain-modeling`).

## Flag ADR conflicts

When your output contradicts an existing ADR, say so explicitly:

> _Contradicts ADR 0011 (hook prerequisite ServiceAccount copy under its own name), but worth reopening because…_

## Name the source of a behaviour claim

In an ADR or a spec, a claim about how existing code or a third-party tool (Helm, Argo CD, External Secrets Operator, Kubernetes) behaves names its source: the template or helper, or the upstream `file:line` at a version. A claim nobody read is marked _unverified_. No decision or acceptance criterion rests on an _unverified_ claim.

ADR 0025 first stated that Helm orders equal-weight hooks by kind; Helm's `hookByWeight.Less` orders them by name.
