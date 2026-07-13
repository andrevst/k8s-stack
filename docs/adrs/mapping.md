# Codebase Architecture Mapping - LGTM Observability Platform

## Project Overview

**Name**: Central Observability Platform (LGTM on EKS)
**Purpose**: Single pane of glass for metrics, logs, and traces across a multi-account AWS estate. Stores and queries telemetry from ECS Fargate, ECS Anywhere, EC2, EKS, and kops workloads.
**Type**: IaC + GitOps platform — no application code, no build pipeline, no test suite.
**Languages**: HCL (Terraform), YAML (ArgoCD manifests, Helm values, Kubernetes resources), JSON (IAM policies).
**File count**: ~73 files (per CLAUDE.md reference to graph coverage).
**Environments**: nonproduction, production — identical module graph, different variable values.

---

## Technology Stack

### Infrastructure as Code
- **Terraform >= 1.11**: five native-resource modules, two environment roots, S3 backend with native state locking (`use_lockfile`), AWS provider `~> 6.0`.
- **Atlantis**: PR-driven plan/apply, one project per environment, auto-plan on shared module changes.

### GitOps / In-Cluster
- **ArgoCD**: app-of-apps pattern, one root Application per environment, one child Application per platform component.
- **Helm**: all in-cluster workloads delivered as Helm charts via ArgoCD `sources[]` multi-source.
- **Helm values files**: per-environment YAML files in `gitops/values/<env>/`; `valuesObject` used for small inline overrides on some add-ons.

### Observability Stack (LGTM)
- **Mimir** (`mimir-distributed` Helm chart): long-term metrics on S3.
- **Loki** (`loki` distributed Helm chart): log aggregation on S3, TSDB index schema v13.
- **Tempo** (`tempo-distributed` Helm chart): distributed traces on S3, metrics-generator feeds span metrics into Mimir.
- **Grafana** (`grafana` Helm chart): query UI, dashboards, alerting, SSO; state in Aurora Serverless v2 Postgres.
- **OTel Collector** (`opentelemetry-collector` Helm chart): gateway mode, receives OTLP, sets `X-Scope-OrgID`, fans out to all three backends.

### Platform Add-ons
- **Karpenter**: self-managed, three node pools (bootstrap/stateful/elastic); AWS-side plumbing in Terraform, controller and NodePools via ArgoCD.
- **AWS Load Balancer Controller**: provisions the internal ALB (Grafana/Headlamp) and private NLB (OTLP ingest).
- **ExternalDNS**: writes Route53 records into the private hosted zone.
- **cert-manager**: DNS-01 certificates against the private Route53 zone.
- **External Secrets Operator (ESO)**: syncs Grafana DB credentials and `obs/*` platform secrets from Secrets Manager into Kubernetes Secrets.
- **Headlamp**: web Kubernetes UI, served behind the internal ALB.
- **metrics-server**: HPA/VPA resource metric source.

### AWS Services
- **EKS**: control plane, API-mode access entries, core add-ons (vpc-cni, coredns, kube-proxy, aws-ebs-csi-driver).
- **S3**: four telemetry buckets (mimir-blocks, mimir-ruler, loki-chunks, tempo-traces) + one state bucket per environment.
- **Aurora Serverless v2 (PostgreSQL)**: Grafana external database.
- **Route53 private hosted zone**: internal DNS (`obs.internal`).
- **VPC Endpoints**: one S3 gateway endpoint + seven interface endpoints (ecr.api, ecr.dkr, sts, ec2, eks, sqs, elasticloadbalancing).
- **KMS**: optional SSE-KMS on S3 and Aurora; falls back to SSE-S3/AES256 if no key ARN is provided.
- **IAM / IRSA**: per-component roles (Mimir, Loki, Tempo, ESO, EBS CSI, LB Controller, ExternalDNS, cert-manager, Karpenter controller+node).
- **SQS + EventBridge**: Karpenter Spot interruption and health-event handling.
- **Secrets Manager**: RDS master password (AWS-managed), platform secrets under `obs/` prefix.

---

## Context Notes (from existing ADRs cross-referenced with code)

| ADR | What the code shows |
|-----|---------------------|
| ADR-1 (ArgoCD) | `gitops/bootstrap/nonproduction/project.yaml` restricts `destinations` to `obs-nonprod`, enforcing the explicit-destination guardrail. `karpenter-resources` ships as a separate Application so controller chart bumps cannot silently rewrite NodePool specs. |
| ADR-3 (AWS LBC) | OTel gateway `service.yaml` uses NLB annotations; Grafana `ingress.yaml` uses ALB annotations. No ingress-nginx anywhere. |
| ADR-4 (cert-manager) | `cert-manager.yaml` sets `dns01RecursiveNameserversOnly: true` for the private zone. |
| ADR-5/11 (Karpenter) | `karpenter.tf` carries the full self-managed plumbing (SQS, EventBridge, IRSA, instance profile). Both NodePools reference a single shared `EC2NodeClass`. |
| ADR-6 (Access Entries) | `k8s-access/main.tf` uses AWS-managed access policies instead of hand-rolled ClusterRoles. |
| ADR-7 (OTel) | Gateway uses `otel/opentelemetry-collector-contrib` image. Tenant mapping is in the `attributes/tenant` processor. |
| ADR-8 (S3 state) | `backend.tf` uses `use_lockfile = true`, no DynamoDB resource exists in the codebase. |
| ADR-10 (IRSA) | All components still use IRSA (`eks.amazonaws.com/role-arn` annotation). Pod Identity migration is documented in `iam.tf` but not yet implemented in code. |
| ADR-12 (Atlantis) | `atlantis.yaml` has `parallel_plan: true`, `parallel_apply: false`, and `apply_requirements: [approved, mergeable, undiverged]`. |

---

## System Modules

### Module Index

| ID | Name | Layer | Location | Scope |
|----|------|-------|----------|-------|
| TF-NETWORK | Network | IaC | `terraform/modules/network/` | Medium — 3 files, VPC + subnets + endpoints |
| TF-EKS | EKS Cluster | IaC | `terraform/modules/eks/` | Large — 7 files, control plane + IAM + Karpenter |
| TF-DATA | Data Layer | IaC | `terraform/modules/data/` | Medium — 5 files, S3 + Aurora + IRSA + ESO |
| TF-DNS | DNS | IaC | `terraform/modules/dns/` | Small — 2 files, Route53 + IRSA for ExternalDNS/cert-manager |
| TF-ACCESS | Cluster Access | IaC | `terraform/modules/k8s-access/` | Small — 2 files, EKS Access Entries |
| TF-ENVS | Environment Roots | IaC | `terraform/environments/*/` | Small — 9 files per env, wires all modules |
| GO-BOOTSTRAP | ArgoCD Bootstrap | GitOps | `gitops/bootstrap/*/` | Small — 2 files, root Application + AppProject |
| GO-LGTM | LGTM Stack | GitOps | `gitops/apps/*/mimir.yaml`, `loki.yaml`, `tempo.yaml`, `grafana.yaml`, `otel-gateway.yaml` + `gitops/values/*/` for each | Large — 10 Application manifests + 5 values files |
| GO-ADDONS | Platform Add-ons | GitOps | `gitops/apps/*/` (9 add-on Applications) | Medium — 9 manifests, 1 values file (karpenter) |
| GO-KARPENTER | Karpenter Resources | GitOps | `gitops/manifests/*/karpenter/` | Small — 3 manifests (EC2NodeClass + 2 NodePools) |
| CI-ATLANTIS | Atlantis Config | CI/CD | `atlantis.yaml` | Small — 1 file |

---

### TF-NETWORK: Network

**Purpose**: Provision the VPC, multi-AZ subnets, NAT gateways, and VPC endpoints for the private observability cluster.
**Location**: `terraform/modules/network/`
**Key Components**:
- `/16` VPC with three private `/20` subnets (nodes + pods) and three public `/24` subnets (NAT only).
- NAT gateway count is environment-controlled: `single_nat_gateway = true` in nonprod, `false` (one per AZ) in prod.
- One S3 gateway VPC endpoint (free, keeps S3 traffic off NAT).
- Seven interface VPC endpoints (ecr.api, ecr.dkr, sts, ec2, eks, sqs, elasticloadbalancing) for fully private cluster operation.
- Subnet tags for AWS LB Controller discovery (`kubernetes.io/role/internal-elb`) and Karpenter discovery (`karpenter.sh/discovery`).

**Technologies**: Terraform, AWS VPC, AWS VPC Endpoints.
**Dependencies**: None (foundational layer).
**Patterns**: All nodes stay in private subnets. Public subnets exist solely for NAT gateway placement. S3 gateway endpoint eliminates NAT cost for the platform's highest-volume data path (LGTM object writes/reads).
**Key Files**: `main.tf`, `endpoints.tf`, `variables.tf`.
**Scope**: Medium — 4 files.

---

### TF-EKS: EKS Cluster

**Purpose**: Provision the EKS control plane, core managed add-ons, a bootstrap node group, and all IAM/Karpenter AWS-side infrastructure.
**Location**: `terraform/modules/eks/`
**Key Components**:
- EKS cluster in API authentication mode, `bootstrap_cluster_creator_admin_permissions = false`.
- Control plane logging enabled on all five log types from day one.
- Managed add-ons: vpc-cni, coredns, kube-proxy, aws-ebs-csi-driver (with IRSA).
- Bootstrap managed node group (On-Demand, `m6i.large`, 2–4 nodes) to host Karpenter and ArgoCD before Karpenter takes over.
- OIDC provider for IRSA.
- Karpenter AWS infrastructure: SQS interruption queue, four EventBridge rules (spot interruption, rebalance, state-change, health), controller IRSA role + policy, node instance profile.
- LB Controller IRSA role (vendored IAM policy JSON in `policies/`).

**Technologies**: Terraform, EKS, EC2, IAM, SQS, EventBridge.
**Dependencies**: TF-NETWORK (private subnet IDs, VPC ID).
**Patterns**: Clean Terraform/GitOps seam: Terraform creates the AWS-side plumbing; ArgoCD installs the Karpenter controller and NodePools. IRSA used throughout (Pod Identity migration documented but not yet implemented).
**Key Files**: `eks.tf`, `iam.tf`, `karpenter.tf`, `irsa-addons.tf`, `variables.tf`.
**Scope**: Large — 8 files.

---

### TF-DATA: Data Layer

**Purpose**: All stateful AWS resources — S3 telemetry buckets, per-component IRSA roles, Grafana Aurora database, and ESO IRSA role.
**Location**: `terraform/modules/data/`
**Key Components**:
- Four S3 buckets (`mimir-blocks`, `mimir-ruler`, `loki-chunks`, `tempo-traces`): versioned, public-access blocked, SSE-KMS or SSE-S3, per-signal lifecycle rules.
- Incomplete multipart upload cleanup (7 days) applied to all buckets.
- Per-component IRSA roles (Mimir, Loki, Tempo) — each scoped to only its own bucket(s).
- Aurora Serverless v2 cluster for Grafana: RDS-managed master password (written to Secrets Manager automatically), `manage_master_user_password = true`.
- ESO IRSA role: scoped to the RDS secret ARN + `obs/*` prefix in Secrets Manager.

**Technologies**: Terraform, S3, Aurora Serverless v2, Secrets Manager, IAM.
**Dependencies**: TF-NETWORK (subnet IDs, VPC ID), TF-EKS (OIDC provider, cluster SG).
**Patterns**: No static credentials anywhere; Secrets Manager holds the only secret (RDS password). KMS key ARN is optional — defaults to SSE-S3 (AES256) if not provided.
**Key Files**: `s3.tf`, `grafana-db.tf`, `irsa.tf`, `eso.tf`, `variables.tf`.
**Scope**: Medium — 6 files.

---

### TF-DNS: DNS

**Purpose**: Private Route53 hosted zone and IRSA roles for ExternalDNS and cert-manager.
**Location**: `terraform/modules/dns/`
**Key Components**:
- One private Route53 hosted zone (default: `obs.internal`), associated with the observability VPC.
- Two IRSA roles sharing one zone-access policy document: `external-dns-route53` and `cert-manager-route53`.
- Policy scoped to the single zone only — neither controller can touch other zones.

**Technologies**: Terraform, Route53, IAM.
**Dependencies**: TF-NETWORK (VPC ID), TF-EKS (OIDC provider ARN and URL).
**Patterns**: Minimal blast radius for DNS controllers — zone-scoped, not account-wide Route53 permissions.
**Key Files**: `main.tf`, `variables.tf`.
**Scope**: Small — 3 files.

---

### TF-ACCESS: Cluster Access

**Purpose**: EKS Access Entries wiring IAM Identity Center roles to tiered cluster access policies.
**Location**: `terraform/modules/k8s-access/`
**Key Components**:
- Three tiers: `platform_admin` → `AmazonEKSClusterAdminPolicy`, `engineer` → `AmazonEKSEditPolicy`, `viewer` → `AmazonEKSViewPolicy`.
- AWS-managed access policies used directly — no hand-rolled ClusterRoles.
- Principal ARNs come from `terraform.tfvars`; populated at bootstrap.

**Technologies**: Terraform, EKS Access Entries, IAM Identity Center.
**Dependencies**: TF-EKS (cluster name).
**Key Files**: `main.tf`, `variables.tf`.
**Scope**: Small — 3 files.

---

### TF-ENVS: Environment Roots

**Purpose**: Wire all five modules together per environment; provide environment-specific variable overrides.
**Location**: `terraform/environments/nonproduction/`, `terraform/environments/production/`
**Key Components**:
- `main.tf`: module calls with environment-specific values (`single_nat_gateway`, `endpoint_public_access`, retention days).
- `backend.tf`: S3 state key per environment, `use_lockfile = true`.
- `versions.tf`: Terraform >= 1.11, AWS provider `~> 6.0`.
- `terraform.tfvars`: account ID placeholder (`000000000000`) and empty access ARN lists.
- `output.tf`: exports for bootstrapping GitOps values (bucket names, IRSA ARNs, DB endpoint).

**Technologies**: Terraform, S3 backend.
**Key Files**: `backend.tf`, `main.tf`, `terraform.tfvars`, `versions.tf`.
**Scope**: Small — 5 files × 2 environments.

---

### GO-BOOTSTRAP: ArgoCD Bootstrap

**Purpose**: The two YAML objects applied by hand once per environment — the ArgoCD AppProject and the root Application.
**Location**: `gitops/bootstrap/nonproduction/`
**Key Components**:
- `project.yaml`: `AppProject` restricting source repos and destinations to `obs-nonprod` only. Acts as a guardrail against mis-targeted applies.
- `root.yaml`: root `Application` pointing at `gitops/apps/nonproduction`, reconciles all child Applications.

**Technologies**: ArgoCD, Kubernetes CRDs.
**Patterns**: App-of-apps. `targetRevision: HEAD` enforces fresh reconciliation on every sync. `destination.name` is always the cluster name, never the in-cluster URL.
**Key Files**: `project.yaml`, `root.yaml`.
**Scope**: Small — 2 files.

---

### GO-LGTM: LGTM Stack

**Purpose**: Helm chart delivery for the four LGTM backends plus the OTel gateway, with per-environment values.
**Location**: `gitops/apps/nonproduction/{mimir,loki,tempo,grafana,otel-gateway}.yaml`, `gitops/values/nonproduction/{mimir,loki,tempo,grafana,otel-gateway}.yaml`
**Key Components**:
- Each Application uses multi-source (`sources[]`): one ref pointing at the Git repo for values, one pointing at the Helm chart registry with a pinned `targetRevision`.
- Values files set: IRSA role ARN, S3 bucket names, multitenancy (`auth_enabled: true`), pool placement (`nodeSelector` + `tolerations`), replica counts.
- `ServerSideApply=true` on all LGTM apps (needed for large CRDs/configmaps).
- `prune: false` on stateful apps (Mimir, Loki, Tempo, Grafana) — prevents accidental deletion.
- Grafana: `grafana.ini.database` points at Aurora; credentials from `envFromSecret: grafana-db-credentials`; `auth.disable_login_form: true`; SSO via `auth.generic_oauth`.
- Datasources provisioned declaratively in the Grafana values file.
- OTel gateway: `attributes/tenant` processor maps `service.namespace` to `X-Scope-OrgID`.

**Technologies**: ArgoCD multi-source, Helm (mimir-distributed, loki, tempo-distributed, grafana, opentelemetry-collector).
**Dependencies**: TF-DATA (S3 buckets, IRSA ARNs, Aurora endpoint), GO-ADDONS (LB Controller for NLB/ALB, cert-manager, ExternalDNS, ESO).
**Key Files**: All 10 manifests + 5 values files.
**Scope**: Large — 15 files.

---

### GO-ADDONS: Platform Add-ons

**Purpose**: Helm-delivered platform controllers — Karpenter, AWS LBC, ExternalDNS, cert-manager, ESO, Headlamp, metrics-server.
**Location**: `gitops/apps/nonproduction/` (9 add-on Application manifests), `gitops/values/nonproduction/karpenter.yaml`
**Key Components**:
- Karpenter: values file references the Terraform-created controller role ARN and SQS queue. Controller is pinned to the bootstrap node pool via `nodeSelector`.
- AWS LBC: `valuesObject` with `clusterName`, `region`, IRSA annotation. No separate values file.
- ExternalDNS: `valuesObject` with `txtOwnerId`, `domainFilters`, IRSA annotation.
- cert-manager: `valuesObject` with `crds.enabled: true`, `dns01RecursiveNameserversOnly: true`, IRSA annotation.
- ESO: `valuesObject` with IRSA annotation only.
- Headlamp, metrics-server: chart defaults only (no `valuesObject` at all after the 803b0a3 refactor).

**Technologies**: ArgoCD, Helm.
**Dependencies**: TF-EKS (cluster name, IRSA ARNs), TF-DNS (IRSA ARNs).
**Patterns**: Small add-ons use `valuesObject` inline; larger ones (Karpenter, LGTM) use a separate `gitops/values/<env>/` file.
**Key Files**: 9 Application manifests, 1 values file.
**Scope**: Medium — 10 files.

---

### GO-KARPENTER: Karpenter Resources

**Purpose**: The Kubernetes CRDs that define Karpenter's node-provisioning behavior, decoupled from the controller chart.
**Location**: `gitops/manifests/nonproduction/karpenter/`
**Key Components**:
- `ec2nodeclass.yaml`: shared `EC2NodeClass` (AL2023 `@latest`, gp3 100Gi encrypted EBS, discovery by tag).
- `nodepool-elastic.yaml`: Spot-first, amd64 m/c/r gen>5, consolidates aggressively (1 min, `WhenEmptyOrUnderutilized`).
- `nodepool-stateful.yaml`: On-Demand only, m/r gen>5, consolidates only on empty nodes, budget `1`, taint `observability.platform/stateful=NoSchedule`.

**Technologies**: Karpenter CRDs (v1 API).
**Patterns**: Shipped as a separate ArgoCD Application from the controller chart so that chart upgrades do not silently rewrite NodePool constraints.
**Key Files**: `ec2nodeclass.yaml`, `nodepool-elastic.yaml`, `nodepool-stateful.yaml`.
**Scope**: Small — 3 files.

---

### CI-ATLANTIS: Atlantis Configuration

**Purpose**: PR automation for Terraform — auto-plan both environments on shared module changes, gate apply on approved + mergeable + undiverged.
**Location**: `atlantis.yaml` (root)
**Key Components**:
- `parallel_plan: true` — both environments plan concurrently, reducing PR wait time.
- `parallel_apply: false` — serializes applies to prevent racing writes on shared modules.
- `when_modified` includes `../../modules/**/*.tf` — a module change autoplans both environments.
- `apply_requirements: [approved, mergeable, undiverged]` — three-way gate before any apply.

**Technologies**: Atlantis, Terraform.
**Key Files**: `atlantis.yaml`.
**Scope**: Small — 1 file.

---

## Cross-Cutting Concerns

### IAM / Identity
- **No static keys anywhere**: all AWS access is IRSA (service accounts) or IAM Identity Center (humans).
- **IRSA proliferation**: 9 roles in the current codebase (cluster, node, EBS CSI, LB Controller, Karpenter controller, Karpenter node, Mimir, Loki, Tempo, ExternalDNS, cert-manager, ESO). ADR-10 notes Pod Identity as the target default but the code remains IRSA-only.
- **Secrets Manager**: single store for all third-party secrets, accessed via ESO with an IRSA role scoped to `obs/*`.

### Tagging
- AWS provider `default_tags` applies `Project`, `Environment`, `ManagedBy` to all resources. Module-level `base_tags` merges in component-specific additions. No tag duplication.

### Multi-environment pattern
- Identical module graph with environment-controlled variables (retention days, NAT count, public access flag, replica counts).
- No Terragrunt — plain Terraform with auto-loaded `.tfvars`.

### Helm values strategy
- Large/complex components: separate `gitops/values/<env>/<component>.yaml` file + `valueFiles` reference.
- Small add-ons: inline `valuesObject` in the Application manifest.
- Chart defaults are not overridden unless the platform's value differs from the chart default (enforced by the 803b0a3 refactor).

### Node pool workload assignment
- Three pools: `bootstrap` (managed node group), `stateful` (On-Demand Karpenter), `elastic` (Spot Karpenter).
- Stateful components opt in via `nodeSelector: observability.platform/pool: stateful` + `tolerations: observability.platform/stateful=NoSchedule`.
- Elastic components use `nodeSelector: observability.platform/pool: elastic` (no taint, so anything without a selector can land here if needed).

### S3 encryption
- All buckets: SSE-KMS when `kms_key_arn` is provided, SSE-S3 (AES256) otherwise. Aurora: KMS always required (nullable in code but enforced in practice for production).

### Chart version pinning
- Every `targetRevision` in every Application manifest is a pinned version with a `# verify against the chart repo at bootstrap` comment. No floating version ranges.
