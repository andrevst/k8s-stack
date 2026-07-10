# AGENTS.md

Instructions for AI coding agents working in this repository. Read this file before making any change.

---

## What this repo is

A central observability platform (LGTM on EKS): Mimir stores metrics, Loki stores logs, Tempo stores traces, and Grafana provides the unified query UI. Terraform provisions all AWS resources; ArgoCD manages everything running inside the cluster. The two tools do not overlap on the same objects.

---

## Repository layout

```
terraform/
  environments/
    nonproduction/      # backend + provider + module wiring + terraform.tfvars
    production/         # same shape; longer retention, HA Grafana DB, multi-AZ NAT
  modules/
    network/            # VPC, subnets, NAT, S3 gateway + interface endpoints
    eks/                # cluster, IAM/OIDC, add-ons, bootstrap node group, Karpenter plumbing
    data/               # S3 buckets, lifecycle, per-component IRSA, Aurora, ESO IRSA
    dns/                # private hosted zone, ExternalDNS + cert-manager IRSA
    k8s-access/         # EKS Access Entries per tier (admin/engineer/viewer)

gitops/
  bootstrap/<env>/      # ArgoCD AppProject + root Application (applied once at cluster birth)
  apps/<env>/           # one Application manifest per platform component
  values/<env>/         # Helm values overrides per component
  manifests/<env>/      # raw Kubernetes manifests (Karpenter NodePool, EC2NodeClass)

docs/                   # Architecture, PRD, FinOps, Reference, Session notes
writting-style.md       # Writing and communication rules: read before editing any .md file
atlantis.yaml           # Atlantis PR automation (one project per environment)
```

---

## Module blast radius

Changes in the wrong module can cause unintended destruction. Match every Terraform change to the correct layer:

| Layer | Module | Owns | Risk if destroyed |
|-------|--------|------|-------------------|
| Network | `network` | VPC, subnets, NAT, endpoints | Catastrophic: all cluster traffic stops |
| Compute | `eks` | Cluster, IAM, bootstrap node group, Karpenter | High: cluster rebuild, data safe in S3/Aurora |
| State | `data` | S3 buckets, Aurora, IRSA roles | Critical: data loss if buckets deleted |
| DNS | `dns` | Private hosted zone, DNS IRSA | Medium: name resolution breaks |
| Access | `k8s-access` | EKS Access Entries | Low: only human access is affected |

When a change spans layers, plan and apply in blast-radius order: `network` first, `k8s-access` last.

---

## Placeholder conventions

- `account_id = "000000000000"` in all tfvars. This is the placeholder for a real AWS account ID.
- Any real resource identifier (ARN, endpoint URL, bucket name suffix, role name) uses `REPLACE` as the placeholder value.
- Never commit a real AWS account ID, ARN, or credential to this repository.

---

## Architectural guardrails

**Terraform/ArgoCD boundary**
- Terraform owns AWS resources. ArgoCD owns Kubernetes resources and Helm releases.
- No `helm_release` in any Terraform module. No `kubectl apply` for ArgoCD-managed objects.
- The seam prevents drift: Terraform has no chart resource to drift on.

**IRSA scoping**
- Each component has its own IAM role scoped to its specific resources: one S3 bucket, one secret ARN, one Route53 zone.
- Do not share an IRSA role between two different components.
- Role definitions live in `terraform/modules/data/irsa.tf` (data-plane components) and `terraform/modules/eks/iam.tf` (cluster add-ons).

**Tags**
- The AWS provider's `default_tags` block in each environment root applies `Project`, `Environment`, and `ManagedBy` to every resource automatically.
- Do not add `base_tags` locals or tag-merge expressions inside modules. The provider handles it.

**Secrets**
- No plaintext secrets in Git. Use AWS Secrets Manager or SSM Parameter Store.
- External Secrets Operator (ESO) syncs them into Kubernetes Secrets. Reference the Secrets Manager path in an `ExternalSecret` manifest.

**ArgoCD destinations**
- Every Application manifest must set `destination.name` to the registered cluster name.
- Never use `server: https://kubernetes.default.svc`. An in-cluster destination makes the target depend on which ArgoCD instance runs the sync, not on anything in Git.

**No public ingest**
- OTLP ingest is private: a PrivateLink-backed NLB. No public endpoint exists for telemetry.
- Grafana and Headlamp are behind an internal ALB (not internet-facing).

**No static AWS credentials**
- All in-cluster AWS access uses IRSA (current standard) or EKS Pod Identity (target for new workloads per ADR-10).
- No `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY` anywhere in the repo.

**EKS access**
- The cluster uses `API` mode (no `aws-auth` ConfigMap). Access is managed via `terraform/modules/k8s-access/`.
- Do not generate or reference `aws-auth` ConfigMap patterns.

---

## Validate before committing

**Terraform:**
```bash
# Format all modules
terraform -chdir=terraform/modules/<module> fmt -recursive

# Validate a specific module
terraform -chdir=terraform/modules/<module> validate

# Format and validate the environment root
terraform -chdir=terraform/environments/nonproduction fmt
terraform -chdir=terraform/environments/nonproduction validate
```

**GitOps manifests:**
- Verify `repoURL` and `targetRevision` match a published Helm chart release.
- Confirm `destination.name` is set (not the in-cluster URL).
- Remove any `valuesObject` entries that repeat a chart's documented default value.
- Confirm no plaintext secret values appear in values files.

---

## Never do

- Commit a real AWS account ID, ARN, or secret.
- Add a `helm_release` resource to any Terraform module.
- Write `server: https://kubernetes.default.svc` in an ArgoCD Application.
- Apply an ArgoCD-managed manifest directly with `kubectl apply`.
- Share an IRSA role between two different components.
- Add `base_tags` locals or per-module tag-merge logic.
- Write `AWS_ACCESS_KEY_ID` or any static credential anywhere in the repo.
- Reference `aws-auth` ConfigMap patterns.

---

## Documentation rules

All `.md` files in `docs/` follow `writting-style.md`. Key points:
- Active voice, US English.
- No em dashes. Use hyphens, colons, commas, or parentheses instead.
- No buzzwords: not "robust," "seamless," "transformative," "game-changer," or similar.
- Ground every claim in a concrete artifact (file path, ADR number, function name).
- ADR references use markdown links to the anchor in `docs/ARCHITECTURE.md`.
