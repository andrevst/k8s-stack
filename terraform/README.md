# Terraform - Observability Platform (draft)

> Draft Terraform for the LGTM-on-EKS platform described in [../docs](../docs). These are skeletons to review and shape, not a finished deployment. Values marked `REPLACE` and account id `000000000000` are placeholders.

## Layout

```
terraform/
  environments/
    nonproduction/        # backend + provider + module wiring + tfvars
  modules/
    eks/                  # cluster, OIDC/IRSA, core add-ons, bootstrap node group, Karpenter plumbing
    observability-storage/# S3 buckets per signal + per-component IRSA roles + lifecycle
    k8s-access/           # tiered EKS Access Entries (admin/engineer/viewer)
```

This mirrors the prior platform's convention: thin per-environment directories (`backend.tf`, `main.tf`, `<env>.tfvars`, `variables.tf`, `output.tf`) that call shared modules. Add `environments/production/` by copying nonproduction and adjusting the backend key, account id, retention, and access lists.

## What was carried over from the prior platform, and what changed

| Pattern | Carried over | Changed for this platform |
|---------|--------------|----------------------------|
| Remote state | S3 backend, one key per env | `encrypt = true` (the prior backend had it off) and native S3 locking (`use_lockfile`, Terraform >= 1.11) instead of a DynamoDB lock table |
| Module structure | env dirs calling shared modules | same |
| Karpenter | interruption SQS + EventBridge + controller IRSA + node instance profile | added rebalance and health event rules; controller/NodePools deployed via ArgoCD, not Helm-in-Terraform |
| Node groups | managed node group with `ignore_changes` on scaling | reduced to a small On-Demand bootstrap pool; Karpenter owns the rest (single-purpose cluster, SCENARIO-NOTES 3) |
| EKS auth | `API_AND_CONFIG_MAP` (clusters predate Access Entries) | `API` mode, no aws-auth ConfigMap, `bootstrap_cluster_creator_admin_permissions = false` (ADR-6) |
| Access entries | one entry per principal per tier, stable keys | principals are full ARNs so IAM Identity Center roles work directly; AWS-managed access policies instead of custom ClusterRoles |
| IRSA | OIDC provider + per-workload roles | one S3 role per LGTM backend, scoped to its own bucket |

## Bootstrap order

1. Create the state bucket once, out of band (native S3 locking needs no lock table).
2. `terraform apply` in `environments/nonproduction` creates the cluster, OIDC/IRSA, S3 buckets, Karpenter plumbing, and Access Entries.
3. Install ArgoCD (the single Helm bootstrap), then let it reconcile Karpenter NodePools, the LGTM stack, and add-ons from Git (ARCHITECTURE ADR-8).
4. Wire the Terraform outputs (`karpenter_controller_role_arn`, `component_irsa_role_arns`, `telemetry_bucket_names`) into the ArgoCD-managed Helm values.

## Commands

```bash
cd environments/nonproduction
terraform init
terraform plan  -var-file=nonproduction.tfvars
terraform apply -var-file=nonproduction.tfvars
```

## Known gaps (intentional, for the review)

- VPC, NAT, and PrivateLink endpoint service are assumed to exist; this draft consumes `vpc_id` and `private_subnet_ids` rather than creating the network. Add a `network` module or reference the existing VPC stack.
- No KMS key resource; `kms_key_arn` defaults to SSE-S3. Add a CMK if SSE-KMS is required.
- ArgoCD bootstrap, Karpenter NodePools/EC2NodeClass, and the LGTM Helm releases are out of scope here by design (GitOps owns them).
- Production environment directory is not included yet; clone nonproduction.
