# CLAUDE.md

Repo-level instructions for Claude Code. These supplement the global `~/.claude/CLAUDE.md`.

---

## Before any change

1. Read `AGENTS.md`: project layout, blast-radius module map, placeholder conventions, and the never-do list.
2. For any documentation edit, read `writting-style.md` first.
3. For Terraform changes, identify the correct module by blast radius before touching code. Prefer the smallest-scope module that owns the resource.
4. For tool choices or architecture changes, read the relevant ADR in `docs/ARCHITECTURE.md` before suggesting alternatives.

---

## Activate before working

`/ponytail`: activates before Terraform or GitOps changes. Enforces YAGNI, deletion over addition, and no unrequested abstractions.

`/ponytail:ponytail-review`: run on any diff before opening a PR to find lines that can be removed without changing behavior.

`/graphify`: builds or queries the knowledge graph when tracing cross-file dependencies or answering architecture questions.

---

## How to navigate this repo

**Start with a question about behavior:** run `/graphify query "<question>"`: the graph at `graphify-out/graph.json` covers all 73 files.

**Terraform change:** read the target module's `variables.tf` and `main.tf` first. Check what environment roots pass into the module (`terraform/environments/*/main.tf`). Validate with `terraform validate` before proposing a diff.

**GitOps change:** read the existing Application manifest in `gitops/apps/<env>/` and the corresponding values file in `gitops/values/<env>/`. Cross-check the chart's documented defaults before adding values overrides. Only set values that differ from the chart default.

**Access change:** all human access changes go through `terraform/modules/k8s-access/`. Read existing entries to match the format (principal ARN structure, policy name). The principal ARN is an IAM Identity Center role ARN.

**New ArgoCD app:** copy the closest existing Application manifest as a starting point. The minimum required fields are `destination.name`, `source.repoURL`, `source.chart`, `source.targetRevision`, and `syncPolicy.automated`.

---

## Key constraints

- `account_id` in tfvars is always `"000000000000"`. Real values use `REPLACE`.
- Never suggest `kubectl apply` for any resource managed by ArgoCD.
- Terraform has five blast-radius layers: `network > eks > data > dns > k8s-access`. Match the change to the correct layer.
- The AWS provider's `default_tags` applies `Project`, `Environment`, `ManagedBy` to every resource. Do not reproduce these in module-level locals.
- Every text output (code comments, documentation, PR descriptions) follows `writting-style.md`.

---

## Project memory

This is a generic, non-client-specific template repository. All content must stay generic. Placeholder conventions: `000000000000` for account IDs, `REPLACE` for real resource identifiers.
