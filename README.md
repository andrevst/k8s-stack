# Observability Platform (LGTM on EKS)

Design and infrastructure for a central observability platform: the Grafana LGTM stack (Loki, Grafana, Tempo, Mimir) on Amazon EKS, monitoring a multi-account, multi-runtime application estate (ECS Fargate, ECS Anywhere, EC2, EKS, kops).

## Contents

| Path | What |
|------|------|
| [docs/PRD.md](./docs/PRD.md) | Product requirements: goals, scope, requirements, success criteria, roadmap |
| [docs/ARCHITECTURE.md](./docs/ARCHITECTURE.md) | arc42 architecture: structure, runtime/deployment views, decisions (ADRs), quality, risks |
| [docs/SCENARIO-NOTES.md](./docs/SCENARIO-NOTES.md) | Refinements: tenant = monitored service; single-purpose cluster scope |
| [docs/FINOPS.md](./docs/FINOPS.md) | FinOps layer: cost model, allocation, controls, operating model |
| [terraform/](./terraform/) | Draft Terraform for the cluster, storage, and access (see its README) |

## Status

Draft for review. The docs are the source of decisions; the Terraform is a skeleton that implements the accepted ADRs and is grounded in patterns proven on a prior multi-cluster EKS platform.

## Reading order

1. PRD for the problem and requirements.
2. ARCHITECTURE for the structure and the decision records.
3. SCENARIO-NOTES and FINOPS for the two refinement layers.
4. terraform/README.md for how the code maps to the decisions.
