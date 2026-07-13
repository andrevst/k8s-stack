# Potential ADR: VPC Endpoint Strategy (Private Cluster Networking)

**Module**: TF-NETWORK
**Category**: Architecture / Security
**Priority**: Must Document (Score: 110)
**Date Identified**: 2026-07-13

---

## What Was Identified

The platform runs a fully private EKS cluster: no node has a public IP, the EKS API endpoint has `endpoint_public_access = false` by default, and all AWS service traffic stays inside the VPC via endpoints. The network module provisions eight VPC endpoints in two categories.

First: one S3 gateway endpoint (free, no per-hour cost, routes S3 traffic via the AWS backbone without touching NAT). This is the critical cost optimization for an observability platform — Mimir, Loki, and Tempo all perform continuous high-volume reads and writes to S3. Routing this traffic through NAT gateways would create significant data-transfer cost (the `endpoints.tf` comment calls S3 "the platform's biggest data mover" and cites it as a rank-2/3 FinOps driver).

Second: seven interface VPC endpoints (ecr.api, ecr.dkr, sts, ec2, eks, sqs, elasticloadbalancing). These enable the private cluster to pull container images (ECR), authenticate (STS), operate Karpenter (EC2, SQS, ELB), and communicate with the EKS control plane — all without NAT or public internet access. Each interface endpoint incurs an hourly cost per AZ, so the list is curated to the minimum set a private EKS cluster with Karpenter needs.

NAT gateways exist for traffic not covered by endpoints (e.g., public image registries like `docker.io`, `public.ecr.aws`, `quay.io`). The NAT count is environment-controlled: one in nonproduction (cost savings), one per AZ in production (AZ-loss tolerance for egress).

## Why This Might Deserve an ADR

- **Impact**: The choice of endpoint scope is a hard constraint on what the cluster can reach privately. Adding a new controller or chart that calls an AWS API not covered by an existing endpoint (e.g., Secrets Manager, SSM, CloudWatch Logs) will fail silently with a timeout until a new interface endpoint is added and Terraform is applied.
- **Trade-offs**: More endpoints = lower NAT cost and higher security (traffic stays on AWS backbone), but each interface endpoint costs ~$7/month/AZ, so the list must be curated. Alternatively, VPC endpoints could be skipped and all traffic routed via NAT — simpler, but exposes the highest-volume data path (S3) to NAT cost and increases blast radius if NAT becomes unavailable.
- **Complexity**: The list of required interface endpoints is non-obvious — it must cover every AWS API called by EKS itself (STS, EC2, EKS), every controller (Karpenter: EC2, SQS, ELB), and every image pull source (ECR). If a new chart pulls from ECR, it is already covered. If it calls Secrets Manager directly, it is not.
- **Team Knowledge**: Operators adding new controllers or charts need to know this endpoint inventory exists and must be extended when new AWS API dependencies are introduced. The absence of a Secrets Manager endpoint is particularly notable given that ESO uses the Secrets Manager API — ESO currently uses the IRSA path through STS (which is endpointed), but the Secrets Manager calls may reach the public endpoint via NAT unless `com.amazonaws.<region>.secretsmanager` is added.

## Evidence Found in Codebase

### Key Files
- [`terraform/modules/network/endpoints.tf`](../../terraform/modules/network/endpoints.tf) — full endpoint list with rationale comment; Secrets Manager notably absent.
- [`terraform/modules/network/main.tf`](../../terraform/modules/network/main.tf) — NAT gateway count logic (`single_nat_gateway` variable).
- [`terraform/modules/network/variables.tf`](../../terraform/modules/network/variables.tf) — `single_nat_gateway` with `default = false` (production default: one per AZ).
- [`terraform/environments/nonproduction/main.tf`](../../terraform/environments/nonproduction/main.tf) — `single_nat_gateway = true` explicitly set for nonprod.

### Impact Analysis
- Introduced: commit `e2d3928` (2026-06-30).
- Affects: all in-cluster components that make AWS API calls; FinOps cost for NAT and interface endpoints.

## Questions to Address in ADR (if created)

- Should a Secrets Manager interface endpoint be added, given ESO's Secrets Manager dependency?
- Is `public.ecr.aws` (used by Karpenter in `gitops/apps/nonproduction/karpenter.yaml`) reachable via the existing `ecr.api`/`ecr.dkr` endpoints, or does it require NAT?
- What is the process for auditing new charts for AWS API dependencies before merging?
- Should SSM (`ssm`, `ssmmessages`, `ec2messages`) endpoints be added to support SSM Session Manager on Karpenter nodes (currently reachable only via NAT, given `AmazonSSMManagedInstanceCore` is attached to the node role)?
- What is the cost model for the current 7 interface endpoints × 3 AZs in production?
