# Potential ADR: Secret Management Strategy (External Secrets Operator)

**Module**: SECRETS (cross-cutting: TF-DATA, GO-ADDONS)
**Category**: Security / Architecture
**Priority**: Must Document (Score: 125)
**Date Identified**: 2026-07-13

---

## What Was Identified

The platform uses External Secrets Operator (ESO) as the Kubernetes-native secret synchronization layer. ESO is installed via ArgoCD (`gitops/apps/nonproduction/external-secrets.yaml`) and backed by an IRSA role (`terraform/modules/data/eso.tf`) scoped to two resources: the RDS master-password secret ARN and all secrets under the `obs/*` prefix in Secrets Manager.

The secret sourcing model is: AWS Secrets Manager holds all sensitive values; ESO syncs them into Kubernetes Secrets on a schedule; application pods reference Kubernetes Secrets (e.g., `envFromSecret: grafana-db-credentials`). No plaintext secrets exist in Git or Terraform state. The RDS master password specifically uses RDS's `manage_master_user_password = true`, which writes and rotates the credential in Secrets Manager automatically — ESO then propagates the rotated value to the pod without manual intervention.

The alternatives (Sealed Secrets, Vault, direct pod-level Secrets Manager SDK access, SOPS) are not present in the codebase and appear not to have been evaluated in any existing documentation. The choice of ESO over alternatives is a primary security architecture decision that affects every component that needs a secret.

## Why This Might Deserve an ADR

- **Impact**: Every secret-consuming component (Grafana, potentially future OIDC clients, Slack/PagerDuty webhooks, any third-party token) is gated on ESO functioning correctly. If ESO is misconfigured or its IRSA role is revoked, no secrets reach the pods — a cluster-wide availability issue.
- **Trade-offs**: ESO with Secrets Manager is the most AWS-native option and eliminates static secrets entirely. However, it introduces a runtime dependency: pods that fail to find their secrets at startup will crash-loop. The alternative (HashiCorp Vault) is more portable but significantly heavier to operate. Sealed Secrets keeps secrets in Git (encrypted) and removes the runtime AWS dependency but requires an in-cluster controller and key management.
- **Complexity**: The current IRSA role is scoped to `obs/*` in Secrets Manager, which requires a naming convention for all platform secrets. This convention is implicit — not documented anywhere in the repository. An ADR would codify the naming scheme.
- **Team Knowledge**: ESO's `ExternalSecret` and `ClusterSecretStore` CRDs are not visible in the codebase yet (they are shipped as part of the application manifests referenced in the Grafana values comment). A new operator needs to understand the two-layer model (IRSA → Secrets Manager → ESO → Kubernetes Secret → pod envFromSecret).

## Evidence Found in Codebase

### Key Files
- [`terraform/modules/data/eso.tf`](../../terraform/modules/data/eso.tf) — IRSA role scoped to `obs/*` and the RDS secret ARN.
- [`terraform/modules/data/grafana-db.tf`](../../terraform/modules/data/grafana-db.tf) — `manage_master_user_password = true`, RDS writes the password to Secrets Manager.
- [`gitops/apps/nonproduction/external-secrets.yaml`](../../gitops/apps/nonproduction/external-secrets.yaml) — ESO Helm chart, `valuesObject` with IRSA annotation.
- [`gitops/values/nonproduction/grafana.yaml`](../../gitops/values/nonproduction/grafana.yaml) — `envFromSecret: grafana-db-credentials`; the ExternalSecret manifest is referenced but not yet present in the repo.
- [`docs/ARCHITECTURE.md` §8.6](../../docs/ARCHITECTURE.md) — brief mention of ESO pattern without tool comparison.

### Impact Analysis
- Introduced: commit `e2d3928` (2026-06-30) for the IRSA role; commit `3d97e23` for the GitOps Application.
- Affects: all secret-consuming components (currently Grafana; future: OIDC clients, notification webhooks).

## Questions to Address in ADR (if created)

- What is the naming convention for Secrets Manager secrets (`obs/<component>/<secret>` pattern)?
- What is the `ClusterSecretStore` definition and where does it live in the GitOps tree?
- What is the rotation propagation behavior — when RDS rotates the Grafana password, how quickly does ESO push it to pods, and does Grafana need a restart?
- How are `ExternalSecret` manifests shipped per application (inline in the values file, as a separate manifest, or as a Helm sub-chart)?
- Was Vault, Sealed Secrets, or SOPS evaluated? If not, why not?
- What is the break-glass procedure if ESO is unavailable and a pod needs its secret?
