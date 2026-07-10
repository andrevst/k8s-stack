# Terraform - Observability Platform (draft)

> Draft Terraform for the LGTM-on-EKS platform described in [../docs](../docs). These are skeletons to review and shape, not a finished deployment. Values marked `REPLACE` and account id `000000000000` are placeholders.

## Layout

```
terraform/
  environments/
    nonproduction/        # backend + provider + module wiring + tfvars
    production/           # same shape; per-AZ NAT, full retention, HA Grafana DB
  modules/
    network/              # VPC, private/public subnets, NAT, S3 gateway + interface endpoints
    eks/                  # cluster, OIDC/IRSA, core add-ons, bootstrap node group, Karpenter plumbing, LB controller IRSA
    data/                 # S3 buckets per signal + per-component IRSA + Grafana Aurora + ESO IRSA
    dns/                  # private hosted zone + ExternalDNS/cert-manager IRSA
    k8s-access/           # tiered EKS Access Entries (admin/engineer/viewer)
```

Thin per-environment directories call shared modules; one state key per environment. Module seams follow the blast-radius boundaries:

| Module | Owns | Why it is separate |
|--------|------|---------------------|
| `network` | VPC, subnets, routing, NAT, VPC endpoints | Longest-lived, least-churned layer; a cluster rebuild (QS-3) must not touch the network, and PrivateLink/TGW attachments hang off it later |
| `eks` | Control plane, core add-ons, bootstrap node group, Karpenter AWS plumbing, LB controller IRSA | The replaceable compute layer: everything here can be destroyed and recreated while network and data survive |
| `data` | Telemetry S3 buckets + lifecycle, per-component IRSA, Grafana Aurora, ESO IRSA | The state that must outlive any cluster (NFR-3, ARCHITECTURE 8.5); guarded separately from compute changes |
| `dns` | Private hosted zone, Route53-scoped IRSA for ExternalDNS/cert-manager | Shared naming/cert surface consumed by both the cluster and future spokes |
| `k8s-access` | EKS Access Entries per tier | Access changes are frequent, small, and security-sensitive; isolating them keeps their plans trivially reviewable |

## What was carried over from the prior platform, and what changed

| Pattern | Carried over | Changed for this platform |
|---------|--------------|----------------------------|
| Remote state | S3 backend, one key per env | `encrypt = true` (the prior backend had it off) and native S3 locking (`use_lockfile`, Terraform >= 1.11) instead of a DynamoDB lock table |
| Module structure | env dirs calling shared modules | network and data split out of the cluster module so state and compute have different blast radii |
| Karpenter | interruption SQS + EventBridge + controller IRSA + node instance profile | added rebalance and health event rules; controller/NodePools deployed via ArgoCD, not Helm-in-Terraform |
| Node groups | managed node group with `ignore_changes` on scaling | reduced to a small On-Demand bootstrap pool; Karpenter owns the rest (single-purpose cluster, SCENARIO-NOTES 3) |
| EKS auth | `API_AND_CONFIG_MAP` (clusters predate Access Entries) | `API` mode, no aws-auth ConfigMap, `bootstrap_cluster_creator_admin_permissions = false` (ADR-6) |
| Access entries | one entry per principal per tier, stable keys | principals are full ARNs so IAM Identity Center roles work directly; AWS-managed access policies instead of custom ClusterRoles |
| IRSA | OIDC provider + per-workload roles | one S3 role per LGTM backend scoped to its own bucket; plus LB controller, ExternalDNS, cert-manager, and ESO roles for the GitOps-managed add-ons |

## Bootstrap order

1. Create the state bucket once, out of band (native S3 locking needs no lock table).
2. First apply per environment is manual (the Atlantis chicken-and-egg, ADR-12): `terraform apply` in `environments/<env>` creates the VPC, cluster, data layer, DNS, Karpenter plumbing, and Access Entries.
3. Install ArgoCD (the single Helm bootstrap), register the cluster under its explicit name, and apply the root app — see [../gitops/README.md](../gitops/README.md).
4. Fill the `REPLACE` markers in `gitops/values/<env>/` from the outputs here (`karpenter_controller_role_arn`, `component_irsa_role_arns`, `telemetry_bucket_names`, `grafana_db_endpoint`, `lb_controller_role_arn`, `external_secrets_role_arn`, `external_dns_role_arn`, `cert_manager_role_arn`).
5. All subsequent Terraform changes go through Atlantis PRs.

## Applying changes: Atlantis (ADR-12)

Day-to-day Terraform runs through [Atlantis](https://www.runatlantis.io/), configured by [`../atlantis.yaml`](../atlantis.yaml): one project per environment, autoplan on PR (a shared-module change plans both environments so the production diff is visible before merge), and apply only via `atlantis apply` after the PR is approved and mergeable. The server runs outside these clusters (management account, ECS Fargate or a small EC2) with Terraform >= 1.11 pinned; see ARCHITECTURE ADR-12 for the decision and alternatives.

Local plans remain useful during development:

```bash
cd environments/nonproduction
terraform init
terraform plan # terraform.tfvars is auto-loaded
```

Local `terraform apply` is reserved for the environment's first bootstrap and break-glass, nothing else.

## Known gaps (intentional, for the review)

- The PrivateLink endpoint service for OTLP ingest (ADR-9) is not created here yet: it fronts the NLB that the AWS LB Controller provisions from the otel-gateway Service, so it lands in a follow-up once the NLB exists (reference it by tag).
- No KMS CMK resource; `kms_key_arn` defaults to SSE-S3 on buckets and the AWS-managed key on Aurora. Add a CMK if SSE-KMS is required.
- ArgoCD bootstrap, Karpenter NodePools/EC2NodeClass, and the LGTM Helm releases live in [../gitops](../gitops) by design (GitOps owns them).
- ADR-10 targets EKS Pod Identity for new workloads; this draft still uses IRSA everywhere. Migrating a component means adding the Pod Identity Agent add-on and an `aws_eks_pod_identity_association`, then dropping its OIDC trust policy.
