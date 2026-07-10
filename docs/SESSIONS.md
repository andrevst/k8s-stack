# Sessions TL;DR

Executive summary of each work session on branch `ponytail-test`. Written for someone joining mid-way and needing context fast.

---

## Session 1: Code review (ponytail)

**Goal:** Find unnecessary complexity in the branch diff (around 2,341 lines added from `main`).

**What was reviewed:** every Terraform module (`network`, `eks`, `data`, `dns`, `k8s-access`), the environment roots, `atlantis.yaml`, and GitOps application manifests.

**Key findings:**

- The `enable_grafana_db` feature flag in `terraform/modules/data/` was always `true` in practice. The boolean guard added `count`-based conditionals everywhere and made resource references unnecessarily verbose (`aws_rds_cluster.grafana[0]`).
- `base_tags` locals in `network` and `dns` modules duplicated tags the AWS provider already applies via `default_tags` (`Project`, `Environment`, `ManagedBy`). Six module variables existed only to feed those locals.
- `nonproduction.tfvars` and `production.tfvars` required a custom Atlantis workflow with `-var-file`. Terraform auto-loads `terraform.tfvars`, so the custom workflow was unnecessary.
- GitOps application values repeated Helm chart defaults (`replicaCount: 1` in headlamp, `--kubelet-insecure-tls=false` in metrics-server).
- The `tls` provider was declared in both environment roots and in `eks/versions.tf`. Terraform aggregates module constraints, so the duplicate declarations were redundant.

**Score:** 132 lines removable, zero behavior change.

---

## Session 2: Apply the review changes

**Goal:** Implement every finding from session 1 on branch `ponytail-test`.

**Changes by file:**

`terraform/modules/data/grafana-db.tf`
- Removed all `count = var.enable_grafana_db ? 1 : 0` guards. Aurora resources are unconditional.
- Hardcoded `backup_retention_period`, `min_capacity`, `max_capacity` directly in the resource blocks.

`terraform/modules/data/variables.tf`
- Removed: `enable_grafana_db`, `grafana_db_min_acu`, `grafana_db_max_acu`, `grafana_db_backup_retention_days`.
- Made required (no default): `vpc_id`, `private_subnet_ids`, `cluster_security_group_id`.

`terraform/modules/data/eso.tf` and `outputs.tf`
- Replaced all `var.enable_grafana_db ? aws_rds_cluster.grafana[0].x : null` expressions with direct references.

`terraform/modules/network/main.tf` and `endpoints.tf`
- Removed `base_tags` local. All resource tags now carry only `{ Name = "..." }`.
- Moved `az_count` to a local constant (3). Removed `var.az_count`, `var.environment`, `var.interface_endpoints`, and `var.tags`.
- `variables.tf` now has 4 variables: `cluster_name`, `region`, `vpc_cidr`, `single_nat_gateway`.

`terraform/modules/dns/main.tf` and `variables.tf`
- Removed `base_tags`, `var.environment`, `var.namespaces`, `var.service_accounts`, `var.tags`.
- Inlined the two DNS controller entries directly in the `for_each`.

`terraform/environments/*/terraform.tfvars`
- Renamed from `nonproduction.tfvars`/`production.tfvars` using `git mv` (history preserved).
- Stripped to minimum: `account_id = "000000000000"` plus empty access lists. All other values use `variables.tf` defaults.

`terraform/environments/*/versions.tf`
- Removed duplicate `tls` provider blocks.

`atlantis.yaml`
- Removed both custom `workflows:` blocks. Projects use the Atlantis default workflow. `terraform.tfvars` is auto-loaded, so no `-var-file` flag is needed.

`gitops/apps/nonproduction/metrics-server.yaml`
- Removed `valuesObject: args: [--kubelet-insecure-tls=false]` (chart default).

`gitops/apps/nonproduction/headlamp.yaml`
- Removed `valuesObject: replicaCount: 1` (chart default).

`terraform/README.md`
- Updated local plan example: `terraform plan -var-file=nonproduction.tfvars` to `terraform plan # terraform.tfvars is auto-loaded`.

---

## Session 3: Knowledge graph (/graphify)

**Goal:** Map every file in the repo into a navigable graph to expose hidden relationships.

**How it works:** graphify runs AST extraction on code files (finds structural edges like imports and calls) and runs semantic extraction on docs (finds conceptual edges like citations and design decisions). Community detection groups related nodes into clusters.

**Results:**
- 73 files scanned, 109 nodes, 165 edges, 15 communities.
- `graphify-out/graph.html`: interactive browser visualization. Open with `open graphify-out/graph.html`.
- `graphify-out/GRAPH_REPORT.md`: audit report listing god nodes (highly connected), surprising connections, and questions worth investigating.
- `graphify-out/graph.json`: raw graph data for programmatic access.

**Why it matters:** the graph shows which components depend on each other in ways that are not visible from reading files individually. It was the navigation layer used for the Q&A sessions below.

---

## Session 4: Architecture Q&A

Design questions answered using the graph and the codebase directly.

---

**Q: Where does ArgoCD run before Karpenter provisions any nodes?**

On the bootstrap managed node group, defined in `terraform/modules/eks/`. This is a fixed-size On-Demand group that exists independently of Karpenter. ArgoCD runs there first. The Karpenter controller is also scheduled on the bootstrap pool (via `nodeSelector: observability.platform/pool: bootstrap`). Once the Karpenter controller is running, it provisions the `system`, `stateful`, and `elastic` node pools for all other workloads.

Concretely: Terraform creates the bootstrap node group. The first manual `helm install argocd` targets that group. ArgoCD then reconciles everything else, including the Karpenter Helm chart, which starts the controller on the bootstrap group and begins provisioning other nodes.

---

**Q: If ArgoCD manages Karpenter, how does the Helm chart configuration not drift in Terraform state?**

Terraform owns only the AWS-side plumbing: IAM role, interruption SQS queue, EventBridge rules, and node instance profile, all in `terraform/modules/eks/karpenter.tf`. It has no `helm_release` resource. ArgoCD owns the Helm chart and the Karpenter CRDs (`NodePool`, `EC2NodeClass`). Because Terraform has no chart resource, there is no Terraform state to drift against. Changes to Karpenter configuration go through ArgoCD (a Git commit), not Terraform.

---

**Q: Is Grafana using an RDS database? Why not a persistent volume?**

Yes, Aurora Serverless v2 (Postgres), defined in `terraform/modules/data/grafana-db.tf`.

A PVC fails for three reasons:
1. Grafana reads its admin credential only on first initialization. If the cluster is rebuilt and the new pod finds an existing PVC, it skips init and never re-reads the credential. Aurora survives the cluster lifecycle independently.
2. `replicas: 2` (Grafana HA) requires a volume with `ReadWriteMany` access mode. EBS is `ReadWriteOnce`. That constraint alone rules out EBS for an HA deployment.
3. EBS-backed DR requires manual snapshot management. Aurora handles backup and point-in-time recovery natively with `backup_retention_period = 7` days.

---

## Session 5: Platform Q&A

How to handle each operational concern on this platform.

---

**Network - how does traffic get in?**

Product account apps send OTLP to a private NLB. That NLB is exposed as an AWS PrivateLink endpoint service. Each product account creates one interface endpoint pointing to it. No public endpoints, no VPC peering, no CIDR overlap issues.

Operators access the cluster (kubectl, internal UIs) via Tailscale (WireGuard mesh, identity-based ACLs) or AWS Client VPN if a third-party mesh is not allowed. Grafana and Headlamp sit behind an internal ALB gated by SSO, reachable over either VPN option.

---

**Storage - where does data live?**

All signal data is on S3. No PVCs in the data path.

| Signal | Bucket | Default retention |
|--------|--------|-------------------|
| Metrics | `obs-mimir-blocks-<env>` | 13 months |
| Logs | `obs-loki-chunks-<env>` | 30 days |
| Traces | `obs-tempo-traces-<env>` | 14 days |

An S3 gateway VPC endpoint in `terraform/modules/network/endpoints.tf` keeps all S3 traffic inside the VPC and off the NAT gateway.

---

**Onboarding an app to the cluster**

1. Add an ArgoCD `Application` manifest to `gitops/apps/<env>/`. ArgoCD reconciles it automatically.
2. If the app needs AWS access: add an IRSA role in Terraform or a Pod Identity association (per ADR-10).
3. If the app needs secrets: add an `ExternalSecret` resource pointing at the Secrets Manager path. ESO syncs it into a Kubernetes Secret.

---

**Onboarding an app to observability**

1. Instrument with an OTel SDK. Set `service.name`, `service.namespace`, and `deployment.environment` as resource attributes. These are required for tenant routing and cross-signal correlation.
2. Configure the SDK exporter to send OTLP/gRPC with TLS to the PrivateLink endpoint (or the NLB directly if inside the same VPC).
3. The OTel gateway inside the cluster derives `X-Scope-OrgID` from `service.namespace` + `deployment.environment`. Apps cannot self-assign a tenant - routing is server-side.

---

**Integrating from an existing product AWS account**

- The product account provisions one VPC interface endpoint pointing at the PrivateLink endpoint service.
- ECS or EC2 sources run ADOT as a sidecar or systemd daemon. ADOT uses IAM sigv4 auth via an instance/task role. No static keys.
- Kubernetes sources (other clusters) run an OTel DaemonSet or pod sidecar with the same exporter config.
- Access management: add the IAM Identity Center principal ARN to the relevant tier in `terraform/modules/k8s-access/` via an Atlantis PR.

---

**Multi-tenancy - how is data isolated?**

Mimir, Loki, and Tempo all use `X-Scope-OrgID` as the tenant key. `auth_enabled: true` rejects requests without it. The OTel gateway sets the header server-side from source attributes so a misconfigured agent cannot write into another tenant's data. Grafana maps tenants to org-scoped datasources, so a user in team A's Grafana org cannot query team B's data.

---

## Session 6: Reference documentation

**Goal:** A single file with official docs and research links for every tool and component.

**Output:** `docs/REFERENCE.md`

**What it covers (17 components, 8 categories):**

| Category | Components |
|----------|-----------|
| GitOps & Delivery | ArgoCD, Atlantis |
| Operator UI | Headlamp, k9s |
| Observability Stack | Mimir, Loki, Tempo, Grafana, OTel Collector, ADOT, Grafana Alloy |
| Networking & Ingress | AWS LB Controller, ExternalDNS, cert-manager, Envoy Gateway |
| Autoscaling | Karpenter, EKS Auto Mode comparison |
| Security & Identity | EKS Access Entries, IAM Identity Center, IRSA, EKS Pod Identity, ESO |
| Infrastructure / IaC | Terraform, terraform-aws-eks community module |
| AWS Platform Services | EKS, S3, Aurora Serverless v2, SQS/EventBridge, PrivateLink, Route53 |

Each entry includes: what the component does, which file or ADR it maps to in this platform, official documentation, and the research links cited in the architecture decisions.
