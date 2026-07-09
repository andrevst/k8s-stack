# Observability Platform (LGTM on EKS)

Design and infrastructure for a central observability platform: the Grafana LGTM stack (Loki, Grafana, Tempo, Mimir) on Amazon EKS, monitoring a multi-account, multi-runtime application estate (ECS Fargate, ECS Anywhere, EC2, EKS, kops).

## Contents

| Path | What |
|------|------|
| [docs/PRD.md](./docs/PRD.md) | Product requirements: goals, scope, requirements, success criteria, roadmap |
| [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md) | arc42 architecture: structure, runtime/deployment views, decisions (ADRs), quality, risks |
| [docs/SCENARIO-NOTES.md](./docs/SCENARIO-NOTES.md) | Refinements: tenant = monitored service; single-purpose cluster scope |
| [docs/FINOPS.md](./docs/FINOPS.md) | FinOps layer: cost model, allocation, controls, operating model |
| [terraform/](./terraform/) | Terraform in five modules (network, eks, data, dns, k8s-access) x two environments (see its README) |
| [gitops/](./gitops/) | ArgoCD app-of-apps: Karpenter, add-ons, and the LGTM stack reconciled from Git |
| [atlantis.yaml](./atlantis.yaml) | PR-driven terraform plan/apply via Atlantis (ARCHITECTURE ADR-12) |

## Status

Draft for review. The docs are the source of decisions; the Terraform and GitOps trees are skeletons that implement the accepted ADRs and are grounded in patterns proven on a prior multi-cluster EKS platform.

## Delivery model

Terraform owns everything up to the AWS boundary (VPC, EKS, S3, Aurora, IAM, DNS) and is applied through Atlantis pull requests. ArgoCD owns everything inside the cluster (Karpenter pools, add-ons, Mimir/Loki/Tempo/Grafana, the OTel gateway) from the `gitops/` tree. The seam is deliberate: the only Terraform outputs that cross it are names and role ARNs fed into Helm values.

## Reading order

1. PRD for the problem and requirements.
2. ARCHITECTURE for the structure and the decision records.
3. SCENARIO-NOTES and FINOPS for the two refinement layers.
4. terraform/README.md and gitops/README.md for how the code maps to the decisions.
