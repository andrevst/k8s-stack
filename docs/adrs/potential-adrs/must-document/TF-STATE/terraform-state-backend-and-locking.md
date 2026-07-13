# Potential ADR: Terraform State Backend and Locking Strategy

**Module**: TF-STATE (cross-cutting: TF-ENVS)
**Category**: Architecture / Technology
**Priority**: Must Document (Score: 125)
**Date Identified**: 2026-07-13

---

## What Was Identified

The codebase uses an S3 remote backend with native state locking via `use_lockfile = true` (Terraform >= 1.11). There is no DynamoDB lock table. One state key per environment. Each environment's `backend.tf` names a dedicated bucket (`obs-nonproduction-tf-state`, implied `obs-production-tf-state`). The `versions.tf` enforces `>= 1.11.0` precisely to enable this locking mode.

This is an active decision with a discarded alternative: prior Terraform convention (and most existing documentation, including what the ARCHITECTURE doc says about ADR-8) still assumes DynamoDB for locking. The code comments in `backend.tf` explicitly call out "no DynamoDB lock table is needed," documenting a deliberate departure from the community-standard S3 + DynamoDB approach. The Terraform version floor at 1.11 is load-bearing: earlier versions do not support native S3 locking.

The state bucket itself is bootstrapped out-of-band (one manual `aws s3api create-bucket` before the first `terraform init`), which is the standard S3 backend chicken-and-egg. The `terraform/README.md` documents this bootstrap step.

## Why This Might Deserve an ADR

- **Impact**: Every Terraform operator, Atlantis upgrade path, and future environment depends on this choice. Changing the locking mechanism requires re-bootstrapping state, coordinating a migration, and updating Atlantis server configuration.
- **Trade-offs**: Native S3 locking simplifies the setup (no DynamoDB table to provision or pay for, no state management module) but requires Terraform >= 1.11 — a hard constraint that affects the Atlantis server image pinning. The DynamoDB alternative works on older Terraform versions and is what most operations teams have existing runbooks for.
- **Complexity**: The version floor propagates: if any module introduces a feature requiring a newer Terraform, the floor rises further and must be coordinated across both the Atlantis server image and developer tooling. The current floor (1.11) is load-bearing for a security reason (locking), not just a convenience feature.
- **Team Knowledge**: Operators accustomed to DynamoDB-based locking may attempt to create a lock table or be confused when the lock behavior is not visible in DynamoDB. The decision needs documentation so the team knows where to look (S3 `.tflock` objects) when debugging stale locks.

## Evidence Found in Codebase

### Key Files
- [`terraform/environments/nonproduction/backend.tf`](../../terraform/environments/nonproduction/backend.tf) — `use_lockfile = true`, no DynamoDB reference.
- [`terraform/environments/nonproduction/versions.tf`](../../terraform/environments/nonproduction/versions.tf) — `required_version = ">= 1.11.0"`, explicitly tied to the locking choice.
- [`terraform/environments/production/backend.tf`](../../terraform/environments/production/backend.tf) — same pattern.
- [`atlantis.yaml`](../../atlantis.yaml) — references the Terraform version requirement indirectly via the server image expectation.

### Impact Analysis
- Introduced: commit `e2d3928` (2026-06-30), first Terraform code drop.
- Affects: both environment roots, Atlantis server image pinning, developer tooling.

## Questions to Address in ADR (if created)

- What is the process when a `.tflock` object is left stale after a crashed plan? (Manual S3 object deletion — document the exact command.)
- Is the state bucket itself protected by versioning and deletion protection? (Not visible in the codebase — may be bootstrapped manually.)
- What is the Atlantis server image pinning strategy to guarantee it always ships Terraform >= 1.11?
- If a future environment needs Terraform < 1.11 (unlikely, but possible for a legacy module), how is the locking discrepancy handled?
