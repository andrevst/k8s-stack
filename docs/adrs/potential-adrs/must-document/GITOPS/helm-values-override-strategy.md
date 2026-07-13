# Potential ADR: Helm Values Override Strategy (valueFiles vs valuesObject)

**Module**: GO-LGTM, GO-ADDONS
**Category**: Architecture / Technology
**Priority**: Must Document (Score: 100)
**Date Identified**: 2026-07-13

---

## What Was Identified

The codebase uses two distinct patterns for supplying Helm values via ArgoCD, and an active refactor (commit `803b0a3`) codified when to use each. The split is:

**Pattern A — separate values file + `valueFiles`**: used for LGTM components (Mimir, Loki, Tempo, Grafana) and Karpenter. These use ArgoCD's multi-source `sources[]` spec: one source is a `ref` pointing at the Git repo, the other is the Helm chart. The `helm.valueFiles` entry references `$values/gitops/values/<env>/<component>.yaml`. This enables structured, reviewable YAML for complex configurations (50+ lines for Mimir/Loki/Tempo, including `structuredConfig`, replica counts, zone-aware replication, node selectors, caching).

**Pattern B — inline `valuesObject`**: used for small add-ons (AWS LBC, ExternalDNS, cert-manager, ESO, external-dns). These use a single Helm source and set values inline in the Application manifest. Values are small (5–15 lines: a service account name, an IRSA ARN, one or two feature flags).

**Pattern C — no override (chart defaults)**: used for Headlamp and metrics-server after commit `803b0a3` removed the only overrides that duplicated chart defaults. No `valuesObject` or `valueFiles` at all — the chart deploys with its defaults.

The refactor commit message documents the explicit rule: do not set values that match the chart default. This is a ponytail-aligned discipline preventing configuration drift where values files grow to include dozens of no-op overrides that obscure which settings actually differ from defaults.

## Why This Might Deserve an ADR

- **Impact**: Every person adding a new ArgoCD Application or extending an existing one needs to know which pattern to use. The wrong choice either creates maintenance burden (a large values file for a 3-line add-on) or loses readability (a complex LGTM config shoehorned into `valuesObject`).
- **Trade-offs**: `valuesObject` is simpler (one file, no multi-source complexity) but scales poorly for large configurations. Separate values files require multi-source ArgoCD syntax and the extra `ref:` source, but produce clean, reviewable diffs when component configuration changes. Chart-defaults-only (Pattern C) is the laziest path but requires the team to actively audit what the chart default is before removing an explicit override.
- **Complexity**: The multi-source pattern (Pattern A) requires ArgoCD 2.6+ and is less familiar than single-source. The `ref:` source syntax is non-obvious and is not documented inside the repo (only visible by reading the manifests). A new contributor might not understand why Mimir has two sources while metrics-server has one.
- **Team Knowledge**: The "do not override chart defaults" rule needs to be actively enforced — there is no automated check. Without an ADR codifying the rule and its rationale, the codebase will accumulate no-op overrides again within weeks of new contributors adding Applications.

## Evidence Found in Codebase

### Key Files
- [`gitops/apps/nonproduction/mimir.yaml`](../../gitops/apps/nonproduction/mimir.yaml) — Pattern A (multi-source + valueFiles).
- [`gitops/apps/nonproduction/external-secrets.yaml`](../../gitops/apps/nonproduction/external-secrets.yaml) — Pattern B (single-source + valuesObject).
- [`gitops/apps/nonproduction/headlamp.yaml`](../../gitops/apps/nonproduction/headlamp.yaml) — Pattern C (no overrides after `803b0a3`).
- [`gitops/apps/nonproduction/metrics-server.yaml`](../../gitops/apps/nonproduction/metrics-server.yaml) — Pattern C.
- All values files in [`gitops/values/nonproduction/`](../../gitops/values/nonproduction/).

### Impact Analysis
- Introduced: commit `e2d3928` for original patterns; `803b0a3` (2026-07-10) for the "no chart-default overrides" rule.
- Affects: all 14 ArgoCD Application manifests; every future Application added to the platform.

## Questions to Address in ADR (if created)

- What is the size/complexity threshold that triggers Pattern A vs Pattern B? (e.g., "> 20 lines of values" or "configuration that differs per environment"?)
- How does the team verify that a value being set actually differs from the chart default? (Manual chart inspection, `helm show values`?)
- Should `valuesObject` vs `valueFiles` split be per-environment (one values file per env per component) or shared where envs are identical?
- Is there a lint/CI check to prevent no-op chart-default overrides from being reintroduced?
- What happens when the upstream chart changes a default that the platform relied on not setting explicitly? (Silent behavior change.)
