# Architectural Analysis Report

Central Observability Platform (LGTM on EKS)

| Field | Value |
|-------|-------|
| Report date | 2026-07-13 |
| Analyzer | Architectural Analyzer agent |
| Codebase path | `/Users/andre/Work/arqui.dev/k8s_project` |
| Current branch | `ponytail-test` |
| Files analyzed | 73 (all non-.git files) |
| Analysis scope | DevOps, SRE, AIOps, Platform Engineering |

---

## 1. Executive Summary

This repository defines a central observability platform built on the Grafana LGTM stack (Loki, Grafana, Tempo, Mimir), deployed on Amazon EKS. The platform ingests telemetry from a multi-account, multi-runtime AWS estate using OpenTelemetry Protocol (OTLP) over private networking, stores all signal data on Amazon S3, and exposes correlated query and alerting through a single Grafana UI.

From an SRE and Platform Engineering perspective, the architecture demonstrates several mature practices:

- A strict two-tool delivery split: Terraform owns all AWS resources, ArgoCD owns all in-cluster workloads. The seam is clean and enforced by convention and documentation.
- Five Terraform modules organized by blast radius, from network (highest risk) to k8s-access (lowest). Each module has an independent state file, so a plan against access entries does not lock the network layer.
- An app-of-apps GitOps pattern with explicit ArgoCD destination names, preventing the cross-cluster mis-targeting incident described in the architecture decision records.
- Per-component IRSA roles that scope each LGTM backend to its own S3 bucket, so a credential compromise in one component does not expose another component's data.
- A Karpenter node pool split (system/stateful/elastic) that protects ingesters from Spot interruption while allowing the read path and gateway tier to run on interruptible capacity.

Three areas deserve continued attention:

1. The PrivateLink endpoint service that exposes the OTLP ingest NLB to monitored accounts is documented as a known gap and has no Terraform resource in the repository. It depends on the NLB ARN produced by ArgoCD, which creates a dependency that neither tool owns fully.
2. All IRSA roles encode the cluster's OIDC issuer URL. Cloning the platform to a second region or account requires updating every trust policy. The architecture decision records identify EKS Pod Identity as the migration target, but the current codebase uses IRSA throughout.
3. There is no explicit meta-observability layer for the platform itself. The platform has no ArgoCD Application or values file for scraping its own component metrics (Mimir self-monitoring, Loki metrics, Tempo metrics, ArgoCD metrics) into the Mimir instance it runs.

---

## 2. System Overview

### Project structure

```
k8s_project/
  AGENTS.md                          Agent instructions: blast-radius map, guardrails, never-do list
  CLAUDE.md                          Claude Code project instructions: navigation, constraints
  README.md                          Project overview
  atlantis.yaml                      Atlantis PR automation: one project per environment
  writting-style.md                  Writing and communication rules for all .md files

  terraform/
    environments/
      nonproduction/                 Environment root: backend, provider, module wiring, tfvars
        backend.tf                   S3 backend with native locking (use_lockfile), no DynamoDB
        main.tf                      Module composition: network -> eks -> data -> dns -> access
        output.tf                    Outputs fed into GitOps values (role ARNs, bucket names, endpoints)
        terraform.tfvars             account_id placeholder, empty access lists
        variables.tf                 Defaults: us-east-1, obs-nonprod, k8s 1.35, VPC 10.64.0.0/16
        versions.tf                  Terraform >= 1.11, AWS provider ~> 6.0
      production/                    Same shape; multi-AZ NAT, 2 Aurora instances, deletion protection
    modules/
      network/                       VPC, 3-AZ subnets, NAT (1 or 3), S3 gateway endpoint, 7 interface endpoints
      eks/                           EKS cluster (API auth mode), OIDC, core add-ons, bootstrap node group, Karpenter plumbing
      data/                          4 S3 buckets, per-component IRSA, Aurora Serverless v2, ESO IRSA
      dns/                           Private Route53 zone, ExternalDNS IRSA, cert-manager IRSA
      k8s-access/                    EKS Access Entries: admin/engineer/viewer tiers

  gitops/
    bootstrap/nonproduction/
      project.yaml                   AppProject: allowlist of source repos and single destination
      root.yaml                      Root Application (applied once): points at apps/nonproduction
    apps/nonproduction/              One Application manifest per component (12 total)
      aws-load-balancer-controller.yaml
      cert-manager.yaml
      external-dns.yaml
      external-secrets.yaml
      grafana.yaml
      headlamp.yaml
      karpenter.yaml
      karpenter-resources.yaml       Separate app for NodePool and EC2NodeClass CRDs
      loki.yaml
      metrics-server.yaml
      mimir.yaml
      otel-gateway.yaml
      tempo.yaml
    values/nonproduction/            Helm values overrides per component
      grafana.yaml                   Aurora endpoint, ESO secret ref, SSO config, ALB ingress
      karpenter.yaml                 Controller role ARN, cluster name, interruption queue
      loki.yaml                      Distributed mode, S3 bucket, IRSA role, chunk/results cache
      mimir.yaml                     S3 buckets, IRSA role, per-tenant limits, zone-aware ingesters
      otel-gateway.yaml              Pipeline config: OTLP receive, tenant routing, fan-out to LGTM
      tempo.yaml                     S3 bucket, IRSA role, metrics-generator writing to Mimir
    manifests/nonproduction/karpenter/
      ec2nodeclass.yaml              Single EC2NodeClass (default): AL2023, gp3 100Gi, encrypted
      nodepool-elastic.yaml          Spot+OD, m/c/r gen>5, 256 CPU / 1024Gi limit
      nodepool-stateful.yaml         OD only, taint, WhenEmpty consolidation, 1 node budget

  docs/
    ARCHITECTURE.md                  arc42 document with 12 ADRs and runtime diagrams
    FINOPS.md                        Cost model, allocation, guardrails, optimization levers
    PRD.md                           Product requirements, stakeholders, phased roadmap
    REFERENCE.md                     Per-component reference: what it is, why chosen, alternatives
    SCENARIO-NOTES.md                Operating scenarios and session notes
    SESSIONS.md                      Session log
    AI-PLAYBOOK.md                   AI tooling guidelines
    agents/
      architectural-analyzer/        (this report)
      component-deep-analyzer/
      dependency-auditor/

  .claude/commands/                  Slash commands for common workflows
    access.md
    adr.md
    app-onboard.md
    otlp-onboard.md
    tf-review.md
```

### Architectural patterns identified

| Pattern | Location | Notes |
|---------|----------|-------|
| App-of-apps GitOps | `gitops/bootstrap/` and `gitops/apps/` | Root Application creates all child Applications |
| Blast-radius module layering | `terraform/modules/` | network > eks > data > dns > k8s-access |
| Per-component IRSA scoping | `terraform/modules/data/irsa.tf` | One role per LGTM backend, scoped to its bucket |
| Distributed microservices mode | `gitops/values/*/mimir.yaml`, `loki.yaml`, `tempo.yaml` | Read/write split, independent scaling per role |
| Node pool tiering | `gitops/manifests/*/karpenter/` | system/stateful/elastic with Spot only on elastic |
| Terraform/ArgoCD seam | `AGENTS.md`, module `versions.tf` | No `helm_release` in Terraform, no `kubectl apply` for ArgoCD objects |
| Zero static credentials | `AGENTS.md`, `terraform/modules/data/irsa.tf` | All AWS access via IRSA; secrets via ESO from Secrets Manager |
| PR-driven Terraform | `atlantis.yaml` | Atlantis runs outside the clusters it manages; dual-env autoplan on module changes |
| Private-only networking | `terraform/modules/network/`, `gitops/values/*/otel-gateway.yaml` | No public ingest; private API endpoint; internal ALB |

---

## 3. Critical Components Analysis

### Coupling definitions for IaC and GitOps components

For infrastructure and GitOps components, coupling is measured structurally rather than at the code level:

**Afferent coupling (Ca)** counts how many other components depend on this component's outputs or existence. For Terraform modules, it is the number of downstream modules that consume this module's outputs. For GitOps Applications, it is the number of other Applications or workloads that require this component to be healthy before they can function. High afferent coupling signals a component whose failure has wide downstream impact.

**Efferent coupling (Ce)** counts how many other components this component depends on to function. For Terraform modules, it is the number of upstream module outputs or AWS resources it consumes. For GitOps Applications, it is the number of other platform components it calls at runtime. High efferent coupling signals a component sensitive to upstream failures.

| Component | Type | Location | Afferent Coupling (Ca) | Efferent Coupling (Ce) | Architectural Role |
|-----------|------|----------|------------------------|------------------------|--------------------|
| `module.network` | Terraform module | `terraform/modules/network/` | 3 (eks, data, dns consume vpc_id and private_subnet_ids) | 0 (no upstream module dependencies) | Foundation: VPC, subnets, NAT, VPC endpoints; blast-radius layer 1 |
| `module.eks` | Terraform module | `terraform/modules/eks/` | 2 (data and dns consume OIDC provider ARN/URL; k8s-access consumes cluster name) | 1 (network: vpc_id, private_subnet_ids, security group) | Cluster control plane, IAM/OIDC, bootstrap node group, Karpenter plumbing |
| `module.data` | Terraform module | `terraform/modules/data/` | 0 (no downstream modules; outputs feed GitOps values out-of-band) | 2 (network: vpc_id, private_subnet_ids; eks: OIDC, security group) | Stateful AWS layer: S3 buckets, IRSA roles, Aurora, ESO IRSA |
| `module.dns` | Terraform module | `terraform/modules/dns/` | 0 (no downstream modules; outputs feed GitOps values out-of-band) | 2 (network: vpc_id; eks: OIDC ARN/URL) | Private Route53 zone, ExternalDNS IRSA, cert-manager IRSA |
| `module.access` (k8s-access) | Terraform module | `terraform/modules/k8s-access/` | 0 | 1 (eks: cluster_name) | EKS Access Entries: admin/engineer/viewer tiers |
| ArgoCD root Application | GitOps bootstrap | `gitops/bootstrap/nonproduction/root.yaml` | 12 (all child Applications) | 1 (Git repository at HEAD) | App-of-apps entry point; applied once at cluster birth |
| AppProject `observability-platform` | GitOps guardrail | `gitops/bootstrap/nonproduction/project.yaml` | 12 (all child Applications are members) | 0 | Source repo and destination allowlist; prevents cross-cluster mis-targeting |
| Karpenter (controller) | GitOps Application | `gitops/apps/nonproduction/karpenter.yaml` | 10 (all workload Applications depend on node provisioning) | 2 (Terraform: controller IRSA role, interruption queue; ECR for the chart) |  Node autoscaler; must be healthy before workloads schedule |
| Karpenter resources | GitOps Application | `gitops/apps/nonproduction/karpenter-resources.yaml` | 10 (node pools must exist before pods can be scheduled) | 1 (Karpenter controller CRDs) | EC2NodeClass and NodePool definitions; decoupled from controller chart upgrades |
| External Secrets Operator | GitOps Application | `gitops/apps/nonproduction/external-secrets.yaml` | 2 (Grafana depends on ESO for DB credential; any future component using ESO) | 1 (Terraform: ESO IRSA role for Secrets Manager access) | Syncs AWS Secrets Manager secrets into Kubernetes Secrets |
| AWS Load Balancer Controller | GitOps Application | `gitops/apps/nonproduction/aws-load-balancer-controller.yaml` | 3 (Grafana ALB, Headlamp ALB, OTel gateway NLB) | 1 (Terraform: LB controller IRSA role) | Provisions ALBs and NLBs from Ingress/Service annotations |
| ExternalDNS | GitOps Application | `gitops/apps/nonproduction/external-dns.yaml` | 2 (Grafana and OTel gateway DNS records) | 1 (Terraform: ExternalDNS IRSA role, Route53 zone) | Writes DNS records into the private hosted zone |
| cert-manager | GitOps Application | `gitops/apps/nonproduction/cert-manager.yaml` | 2 (internal TLS for platform services) | 1 (Terraform: cert-manager IRSA role, Route53 zone for DNS-01) | Issues and renews X.509 certificates for internal hostnames |
| Mimir | GitOps Application | `gitops/apps/nonproduction/mimir.yaml` + values | 2 (Grafana as query datasource; Tempo metrics-generator remote-write) | 2 (Terraform: S3 blocks and ruler buckets + IRSA role; Karpenter for node scheduling) | Long-term metrics storage; ingest via distributor, query via query-frontend |
| Loki | GitOps Application | `gitops/apps/nonproduction/loki.yaml` + values | 1 (Grafana as query datasource) | 2 (Terraform: S3 chunks bucket + IRSA role; Karpenter) | Log aggregation on S3 with TSDB index; chunk and results cache enabled |
| Tempo | GitOps Application | `gitops/apps/nonproduction/tempo.yaml` + values | 1 (Grafana as query datasource) | 3 (Terraform: S3 traces bucket + IRSA role; Karpenter; Mimir distributor for metrics-generator output) | Trace storage on S3; metrics-generator emits span metrics and service graphs |
| OTel Gateway | GitOps Application | `gitops/apps/nonproduction/otel-gateway.yaml` + values | 3 (all telemetry ingest from monitored accounts routes through here) | 3 (Mimir distributor, Loki distributor, Tempo distributor for fan-out) | Stateless OTLP gateway: receives, routes tenant header, fans out to LGTM |
| Grafana | GitOps Application | `gitops/apps/nonproduction/grafana.yaml` + values | 2 (end-user query and alerting; SSO-gated) | 5 (Mimir, Loki, Tempo for queries; Aurora for state; ESO for DB credential; AWS LB Controller for ALB; ExternalDNS for hostname) | Unified query UI and alerting surface; state in external Aurora |
| Aurora Serverless v2 | AWS resource | `terraform/modules/data/grafana-db.tf` | 1 (Grafana reads it for state persistence) | 1 (network: private subnets, cluster security group for ingress) | Grafana state store; survives cluster rebuilds; PITR via RDS |
| S3 telemetry buckets (x4) | AWS resource | `terraform/modules/data/s3.tf` | 3 (Mimir, Loki, Tempo each write and read from their own bucket) | 0 | Object storage backend for all signal data; VPC gateway endpoint routes traffic off NAT |
| SQS interruption queue | AWS resource | `terraform/modules/eks/karpenter.tf` | 1 (Karpenter controller polls it for Spot interruption notices) | 1 (EventBridge rules publish to it) | Advance Spot interruption notice delivery to Karpenter |
| Atlantis server | External system | `atlantis.yaml` (config), external compute | 2 (runs plans for nonproduction and production environments) | 1 (Git provider webhooks, S3 state backend, per-env IAM roles) | PR-driven Terraform plan and apply; runs on external ECS Fargate or EC2 in management account |
| metrics-server | GitOps Application | `gitops/apps/nonproduction/metrics-server.yaml` | 1 (HPA depends on metrics.k8s.io API) | 0 | Kubernetes resource metrics API implementation |
| Headlamp | GitOps Application | `gitops/apps/nonproduction/headlamp.yaml` | 0 (team UI; no platform components depend on it) | 1 (AWS LB Controller for ALB) | Web-based Kubernetes UI; served behind internal ALB and SSO |

---

## 4. Dependency Mapping

### Terraform module dependency chain

The five modules form a directed acyclic graph. Dependencies flow strictly from lower-risk to higher-risk layers; the dependency arrow means "consumes outputs from":

```
network
  |
  +---> eks
  |      |
  |      +---> data <---+
  |      |               |
  |      +---> dns       | (network also feeds data directly)
  |
  +---> data
  |
  +---> dns

eks ---> k8s-access (cluster_name only)
```

In concrete terms:

- `network` has no upstream module dependencies. It is the foundation.
- `eks` consumes `network.vpc_id`, `network.private_subnet_ids`, and `network.node_security_group_id`.
- `data` consumes `network.vpc_id`, `network.private_subnet_ids`, `eks.oidc_provider_arn`, `eks.oidc_provider_url`, and `eks.node_security_group_id`.
- `dns` consumes `network.vpc_id`, `eks.oidc_provider_arn`, and `eks.oidc_provider_url`.
- `k8s-access` consumes `eks.cluster_name`.

Both environment roots (`nonproduction/`, `production/`) call the same five modules with different parameter values. There is no cross-environment dependency.

### GitOps sync order and functional dependency

ArgoCD reconciles all child Applications from the root Application. Sync order is not enforced by ArgoCD sync waves in the current manifests; all 12 Applications reconcile in parallel. Functional dependencies that determine whether a component is usable (not whether it syncs) are:

```
ArgoCD root Application
  |
  +--> Karpenter (controller) --- must schedule before workloads can get nodes
  |       |
  |       +--> Karpenter resources (NodePool/EC2NodeClass)
  |
  +--> External Secrets Operator --- must sync Grafana DB credential before Grafana starts
  |
  +--> AWS Load Balancer Controller --- must reconcile before Ingress/Service LBs exist
  |       |
  |       +--> Grafana (ALB)
  |       +--> Headlamp (ALB)
  |       +--> OTel Gateway (NLB)
  |
  +--> ExternalDNS --- writes DNS records after LBs exist
  |
  +--> cert-manager --- issues internal TLS certificates
  |
  +--> metrics-server --- enables HPA
  |
  +--> Mimir
  |       |
  |       <--- Tempo metrics-generator remote-writes to Mimir distributor
  |
  +--> Loki
  |
  +--> Tempo ---> Mimir (metrics-generator output)
  |
  +--> OTel Gateway ---> Mimir, Loki, Tempo (fan-out)
  |
  +--> Grafana ---> Mimir, Loki, Tempo (query), Aurora (state), ESO (credential)
```

### Bootstrap sequence (once per environment)

1. `terraform apply` (manual, from admin session): creates VPC, EKS cluster, S3 buckets, IRSA roles, Aurora, Route53 zone, Access Entries.
2. ArgoCD installed as the one Helm bootstrap (from the CLI, outside Terraform and outside GitOps, per the README).
3. `kubectl apply` of `gitops/bootstrap/nonproduction/project.yaml` and `root.yaml` (the only manual `kubectl apply` in the platform lifecycle).
4. ArgoCD reconciles all 12 child Applications from Git.

The PrivateLink endpoint service (exposing the OTel ingest NLB to monitored accounts) requires a separate manual step after step 4, because the NLB ARN is only available after ArgoCD syncs the OTel gateway Service. This step is not automated in the repository.

### Signal data flow

```
Monitored account (ECS/EC2/EKS)
  |
  OTel agent / ADOT sidecar
  |  OTLP/gRPC over TLS
  |
  PrivateLink interface endpoint (in monitored account)
  |  (routes to observability account over AWS internal network)
  |
  Private NLB (in observability account VPC, otel-gateway namespace)
  |
  OTel Gateway (Deployment, 3 replicas, elastic Spot pool)
  |  attributes/tenant processor: service.namespace -> X-Scope-OrgID
  |
  +--> Mimir distributor (metrics pipeline, remote-write)
  |       --> Mimir ingester (RF=3, zone-aware, stateful On-Demand pool)
  |               --> S3 mimir-blocks bucket (via VPC gateway endpoint)
  |
  +--> Loki distributor (logs pipeline, OTLP push)
  |       --> Loki ingester (RF=3, stateful On-Demand pool)
  |               --> S3 loki-chunks bucket (via VPC gateway endpoint)
  |
  +--> Tempo distributor (traces pipeline, OTLP)
          --> Tempo ingester (RF=3, stateful On-Demand pool)
                  --> S3 tempo-traces bucket (via VPC gateway endpoint)
                  --> Tempo metrics-generator
                          --> Mimir distributor (span metrics and service graphs)
```

---

## 5. Integration Points

| Integration | Type | Location | Purpose | Risk Level |
|-------------|------|----------|---------|------------|
| Amazon S3 (mimir-blocks, mimir-ruler, loki-chunks, tempo-traces) | AWS managed service | `terraform/modules/data/s3.tf` | Primary telemetry storage for all three signals; compaction and query read | High: data loss if buckets are deleted; S3 is the only long-term store |
| Amazon Aurora Serverless v2 (Postgres) | AWS managed service | `terraform/modules/data/grafana-db.tf` | Grafana state: dashboards, datasources, users, alert history | High: Grafana cannot function without the database; loss of DB = loss of all Grafana state |
| AWS Secrets Manager | AWS managed service | `terraform/modules/data/eso.tf` | Grafana DB credential, OIDC client secrets, Slack/PagerDuty tokens | Medium: ESO retry loop recovers from transient failures; secret rotation requires ESO refresh |
| Amazon Route53 (private hosted zone) | AWS managed service | `terraform/modules/dns/main.tf` | DNS for grafana.nonprod.obs.internal and ingest.nonprod.obs.internal | Medium: DNS failure breaks user access to Grafana and ingest; Route53 is highly available |
| AWS IAM / OIDC (IRSA) | AWS managed service | `terraform/modules/eks/iam.tf`, `data/irsa.tf`, `dns/main.tf` | Pod-level AWS credentials for all in-cluster components | High: misconfigured IRSA trust policies prevent S3 access, breaking ingest and query |
| Amazon EKS control plane | AWS managed service | `terraform/modules/eks/eks.tf` | Kubernetes API server; pod scheduling; add-on lifecycle | Critical: control plane unavailability prevents pod scheduling, rollouts, and operator access |
| Amazon EC2 (Karpenter-managed nodes) | AWS service | `terraform/modules/eks/karpenter.tf`, `gitops/manifests/*/karpenter/` | Compute for all LGTM workloads | High: Karpenter failure with insufficient bootstrap capacity = no new nodes |
| Amazon SQS (Karpenter interruption queue) | AWS managed service | `terraform/modules/eks/karpenter.tf` | Advance Spot termination notices from EventBridge to Karpenter | Medium: without it, Spot interruptions appear as sudden node failures; stateful pool is On-Demand only |
| Amazon EventBridge | AWS managed service | `terraform/modules/eks/karpenter.tf` | Publishes EC2 lifecycle events to the SQS interruption queue | Low: EventBridge is a managed event bus; failures are transient |
| Amazon ECR / public.ecr.aws | AWS managed service / public registry | `gitops/bootstrap/nonproduction/project.yaml` | Karpenter Helm chart source; container images | Medium: ECR interface endpoint is provisioned (private pull); public.ecr.aws pull requires NAT |
| S3 gateway VPC endpoint | AWS VPC feature | `terraform/modules/network/endpoints.tf` | Routes S3 traffic through AWS backbone, off NAT; cost and latency optimization | Low: S3 remains reachable over NAT if the endpoint fails; cost increases |
| Interface VPC endpoints (ECR, STS, EC2, EKS, SQS, ELB) | AWS VPC feature | `terraform/modules/network/endpoints.tf` | Private API access for private cluster operation | Medium: endpoint failure forces traffic through NAT or breaks private-cluster functionality |
| AWS PrivateLink endpoint service (NLB-backed) | AWS network feature | Documented gap; no Terraform resource yet | Cross-account OTLP ingest from monitored accounts | High: without it, monitored accounts cannot send telemetry; must be created manually after ArgoCD syncs the OTel gateway Service |
| GitHub (`github.com/andrevst/k8s-stack.git`) | External Git provider | `gitops/bootstrap/nonproduction/root.yaml`, all Application manifests | Source of truth for all GitOps configuration and Helm values | Critical: ArgoCD cannot reconcile if the Git repository is unreachable; selfHeal retries but prolonged outage blocks all changes |
| Grafana Helm chart repository (`grafana.github.io/helm-charts`) | External Helm registry | `gitops/apps/nonproduction/grafana.yaml`, `mimir.yaml`, `loki.yaml`, `tempo.yaml` | Mimir, Loki, Tempo, Grafana Helm charts | Medium: pinned `targetRevision` prevents unintended upgrades; chart unavailability blocks new deployments only |
| Jetstack Helm repository (`charts.jetstack.io`) | External Helm registry | `gitops/apps/nonproduction/cert-manager.yaml` | cert-manager Helm chart | Low: pinned version; only affects new deployments |
| AWS EKS charts (`aws.github.io/eks-charts`) | External Helm registry | `gitops/apps/nonproduction/aws-load-balancer-controller.yaml` | AWS LB Controller Helm chart | Low: pinned version; only affects new deployments |
| External Secrets Operator registry (`charts.external-secrets.io`) | External Helm registry | `gitops/apps/nonproduction/external-secrets.yaml` | ESO Helm chart | Low: pinned version |
| OpenTelemetry Helm charts (`open-telemetry.github.io/opentelemetry-helm-charts`) | External Helm registry | `gitops/apps/nonproduction/otel-gateway.yaml` | OTel Collector gateway Helm chart | Low: pinned version |
| metrics-server registry (`kubernetes-sigs.github.io/metrics-server`) | External Helm registry | `gitops/apps/nonproduction/metrics-server.yaml` | metrics-server Helm chart | Low: pinned version |
| Headlamp registry (`kubernetes-sigs.github.io/headlamp`) | External Helm registry | `gitops/apps/nonproduction/headlamp.yaml` | Headlamp Helm chart | Low: operator UI only; no platform data path |
| ExternalDNS registry (`kubernetes-sigs.github.io/external-dns`) | External Helm registry | `gitops/apps/nonproduction/external-dns.yaml` | ExternalDNS Helm chart | Low: pinned version |
| AWS ACM (referenced in values) | AWS managed service | `gitops/values/nonproduction/grafana.yaml` | TLS certificate for the Grafana internal ALB | Medium: `REPLACE-acm-certificate-arn` placeholder; requires pre-provisioned ACM certificate |
| IAM Identity Center (AWS SSO) | AWS managed service | `terraform/modules/k8s-access/main.tf`, `gitops/values/nonproduction/grafana.yaml` | Human cluster access via Access Entries; Grafana SSO via OIDC | Medium: SSO outage prevents human access to Grafana and the cluster API; LGTM data plane continues |
| Slack / PagerDuty / email | External services | Documented in `docs/ARCHITECTURE.md` section 6.4 | Alert notification routing from Alertmanager | Low for platform health; High for on-call notification |
| Atlantis (external server) | Self-hosted, ECS Fargate or EC2 | `atlantis.yaml` | PR-driven Terraform plan and apply | Medium: Atlantis outage blocks all Terraform changes via PRs; out-of-band manual apply remains available |
| OpenCost | Optional add-on | `docs/FINOPS.md` | Per-namespace Kubernetes cost attribution | Low: optional; no current Application manifest in the repository |

---

## 6. Architectural Risks and Single Points of Failure

| Risk Level | Component | Issue | Impact | Details |
|------------|-----------|-------|--------|---------|
| Critical | GitHub repository | ArgoCD selfHeal requires continuous Git access | All GitOps reconciliation stops during a prolonged Git outage | ArgoCD retries, but no changes can land. Existing Applications continue running in their last-synced state. No fallback registry or mirror is documented. |
| Critical | EKS control plane (single region) | Entire platform runs in `us-east-1` | Regional AWS outage takes down the control plane and the query surface | Multi-AZ node spread covers AZ failures; a full regional outage is unmitigated. The ARCHITECTURE doc notes hub-and-spoke extensibility to per-region hubs but this is not implemented. |
| High | PrivateLink endpoint service (gap) | No Terraform resource for the NLB endpoint service | Monitored accounts cannot send telemetry until manually created after ArgoCD syncs | Documented as a known gap in `docs/REFERENCE.md`. The NLB ARN is only available post-ArgoCD-sync, creating a sequencing dependency neither tool owns. |
| High | Single-AZ NAT gateway (nonproduction) | `single_nat_gateway = true` in nonproduction | An AZ loss in nonproduction takes down all outbound internet egress (image pulls, non-endpoint AWS APIs) | Production uses one NAT per AZ. Nonproduction accepts this as a cost trade-off per the code comments. Not a risk in production. |
| High | Aurora Serverless v2 single instance (nonproduction) | `grafana_db_instance_count = 1` in nonproduction | Grafana loses its state store if the single Aurora instance fails | Production uses 2 instances with deletion protection. Nonproduction uses 1 instance without deletion protection. The `grafana_db_deletion_protection = false` default means a `terraform destroy` in nonproduction destroys Grafana state. |
| High | IRSA trust policy coupling | All IRSA role trust policies encode the cluster's OIDC issuer URL | Creating a second cluster (disaster recovery, second region) requires updating every trust policy | ADR-10 identifies EKS Pod Identity as the migration target, but no migration has been performed. Affects: Mimir, Loki, Tempo, EBS CSI, LB controller, ExternalDNS, cert-manager, ESO IRSA roles. |
| High | No meta-observability | The platform has no dedicated monitoring of its own components in the codebase | Alerting on Mimir ingester saturation, Loki compactor lag, ArgoCD sync failures, or Karpenter provisioning failures requires configuration not present in the repository | The FINOPS doc mentions self-monitoring costs but there is no ArgoCD Application, ServiceMonitor, or PrometheusRule for platform self-monitoring. |
| Medium | `targetRevision: HEAD` on Git sources | Root Application and karpenter-resources Application use `HEAD`, not a pinned tag | A bad commit to the default branch immediately reconciles into the cluster without a staged review | LGTM components and add-on charts are pinned by Helm `targetRevision`. The Git path references use `HEAD`, which is consistent with the app-of-apps pattern but creates a direct coupling between the default branch and the running cluster. |
| Medium | ACM certificate placeholder | `REPLACE-acm-certificate-arn` in `gitops/values/nonproduction/grafana.yaml` | Grafana Ingress will fail to create a valid ALB listener until a real ACM ARN is substituted | This is a bootstrap-time gap. The ACM certificate must be provisioned out-of-band (or via a separate Terraform resource not present in the modules) and the ARN patched into the values file before Grafana becomes accessible. |
| Medium | Karpenter controller on bootstrap pool only | `nodeSelector: observability.platform/pool: bootstrap` in `gitops/values/nonproduction/karpenter.yaml` | Karpenter controller runs only on the managed bootstrap node group | If the bootstrap node group shrinks to zero (or an AZ failure covers all bootstrap nodes in nonproduction with its single NAT), Karpenter cannot scale up new nodes. The bootstrap pool is On-Demand and sized at 2 nodes minimum, which mitigates but does not eliminate this. |
| Medium | Grafana DB endpoint placeholder | `REPLACE-grafana-db-endpoint:5432` in `gitops/values/nonproduction/grafana.yaml` | Grafana cannot connect to Aurora until the real endpoint is substituted after `terraform apply` | This is an expected bootstrap step, not a design flaw, but it means the values file must be updated from Terraform outputs before Grafana syncs successfully. |
| Medium | Tempo metrics-generator fan-out to Mimir via in-cluster DNS | `url: http://mimir-distributor.mimir.svc:8080/api/v1/push` in `gitops/values/nonproduction/tempo.yaml` | Mimir distributor unavailability breaks Tempo metrics-generator; Tempo traces continue but RED metrics from spans are not produced | The cross-component dependency is unguarded. A Mimir outage silently drops span metrics without alerting on the Tempo side. |
| Medium | OTel gateway tenant routing via `service.namespace` | `from_attribute: service.namespace` in `gitops/values/nonproduction/otel-gateway.yaml` | Sources that do not set `service.namespace` fall back to the `TENANT_FALLBACK` environment variable | The fallback variable is referenced but its value is not set in the values file. Sources without `service.namespace` will produce metrics under the fallback tenant or fail. The fallback value needs to be explicitly configured. |
| Low | No Helm `valuesObject` vs `valueFiles` consistency | Some Applications use `valuesObject` (inline, external-secrets, cert-manager, external-dns, aws-lb-controller, headlamp) and others use `valueFiles` references (mimir, loki, tempo, grafana, karpenter, otel-gateway) | Two configuration patterns; inline `valuesObject` values are not in version-controlled value files | This is not a bug but a structural inconsistency. Inline `valuesObject` values are harder to diff in PRs and cannot be referenced by other tooling. |
| Low | `engineer` Access Entry scope is cluster-wide | `access_scope.type = "cluster"` in `terraform/modules/k8s-access/main.tf` for the engineer tier | Engineers with the `AmazonEKSEditPolicy` can edit resources in any namespace, not just their team's namespace | The architecture document acknowledges this as a coarse default. Namespace-scoped access would require per-namespace access associations, which increases Terraform resource count proportional to namespace count. |

---

## 7. Technology Stack Assessment

### Infrastructure and delivery

| Technology | Version | Location | Purpose |
|-----------|---------|----------|---------|
| Terraform | >= 1.11.0 | `terraform/environments/*/versions.tf` | Infrastructure provisioning; 1.11 required for GA S3 native locking |
| AWS provider (hashicorp/aws) | ~> 6.0 (locked: 6.53.0) | `.terraform.lock.hcl` | AWS resource management; v6 is a breaking release from v5 |
| TLS provider (hashicorp/tls) | ~> 4.0 (locked: 4.3.0) | `.terraform.lock.hcl` | OIDC thumbprint computation for the OIDC provider |
| Atlantis | Not pinned in repo (server-side) | `atlantis.yaml` | PR-driven Terraform plan/apply; runs outside the cluster |
| ArgoCD | Not pinned (bootstrapped from CLI) | `gitops/bootstrap/` | GitOps engine; app-of-apps pattern |

### Kubernetes and EKS

| Technology | Version | Location | Purpose |
|-----------|---------|----------|---------|
| Amazon EKS | 1.35 | `terraform/environments/*/variables.tf` | Kubernetes control plane; API auth mode |
| Amazon Linux 2023 (AL2023) | `@latest` alias | `gitops/manifests/*/karpenter/ec2nodeclass.yaml` | Node OS for Karpenter-provisioned instances |
| Karpenter | 1.6.0 (chart) | `gitops/apps/nonproduction/karpenter.yaml` | Node autoscaler; self-managed path |
| EKS add-ons (vpc-cni, coredns, kube-proxy, aws-ebs-csi-driver) | EKS default versions | `terraform/modules/eks/eks.tf` | Core cluster add-ons; managed by Terraform |
| metrics-server | 3.13.0 (chart) | `gitops/apps/nonproduction/metrics-server.yaml` | Kubernetes resource metrics API |

### LGTM observability stack

| Technology | Chart version | Location | Purpose |
|-----------|--------------|----------|---------|
| Grafana Mimir (mimir-distributed) | 5.8.0 | `gitops/apps/nonproduction/mimir.yaml` | Long-term metrics storage; Prometheus-compatible |
| Grafana Loki | 6.36.0 | `gitops/apps/nonproduction/loki.yaml` | Log aggregation; distributed mode; TSDB index |
| Grafana Tempo (tempo-distributed) | 1.48.0 | `gitops/apps/nonproduction/tempo.yaml` | Trace storage; metrics-generator for span metrics |
| Grafana | 9.4.0 (chart) | `gitops/apps/nonproduction/grafana.yaml` | Query UI; alerting; SSO via IAM Identity Center OIDC |
| OpenTelemetry Collector (contrib) | 0.131.0 (chart) | `gitops/apps/nonproduction/otel-gateway.yaml` | OTLP gateway; tenant routing; fan-out to LGTM |

### Platform add-ons

| Technology | Chart version | Location | Purpose |
|-----------|--------------|----------|---------|
| AWS Load Balancer Controller | 1.14.0 | `gitops/apps/nonproduction/aws-load-balancer-controller.yaml` | Provisions ALBs and NLBs from Ingress/Service |
| External Secrets Operator | 0.18.2 | `gitops/apps/nonproduction/external-secrets.yaml` | Syncs Secrets Manager secrets into Kubernetes Secrets |
| ExternalDNS | 1.19.0 | `gitops/apps/nonproduction/external-dns.yaml` | Writes Route53 records from Ingress/Service annotations |
| cert-manager | v1.18.2 | `gitops/apps/nonproduction/cert-manager.yaml` | X.509 certificate lifecycle; Route53 DNS-01 issuer |
| Headlamp | 0.36.0 | `gitops/apps/nonproduction/headlamp.yaml` | Web-based Kubernetes UI; CNCF Sandbox |

### AWS services consumed

| Service | Location | Notes |
|---------|----------|-------|
| Amazon S3 | `terraform/modules/data/s3.tf` | 4 buckets: mimir-blocks, mimir-ruler, loki-chunks, tempo-traces |
| Amazon EKS | `terraform/modules/eks/eks.tf` | Control plane, access entries, add-ons |
| Amazon Aurora Serverless v2 (Postgres) | `terraform/modules/data/grafana-db.tf` | Grafana state; 0.5-4 ACU range |
| AWS Secrets Manager | `terraform/modules/data/eso.tf` | Grafana DB credential; `obs/*` platform secrets |
| Amazon Route53 (private hosted zone) | `terraform/modules/dns/main.tf` | `nonprod.obs.internal` / `obs.internal` |
| Amazon EC2 (Karpenter-provisioned) | `terraform/modules/eks/karpenter.tf` | m, c, r families, generation > 5 |
| Amazon SQS | `terraform/modules/eks/karpenter.tf` | Karpenter interruption queue |
| Amazon EventBridge | `terraform/modules/eks/karpenter.tf` | 4 rules: spot interruption, rebalance, state change, health |
| AWS IAM (roles, OIDC provider) | Multiple modules | IRSA for all in-cluster AWS access |
| AWS IAM Identity Center | `terraform/modules/k8s-access/main.tf` | Human cluster access and Grafana SSO |
| VPC gateway endpoint (S3) | `terraform/modules/network/endpoints.tf` | Free; routes S3 traffic off NAT |
| VPC interface endpoints (7) | `terraform/modules/network/endpoints.tf` | ecr.api, ecr.dkr, sts, ec2, eks, sqs, elasticloadbalancing |
| AWS ACM | Referenced in `gitops/values/nonproduction/grafana.yaml` | TLS at the internal ALB; requires out-of-band provisioning |
| AWS PrivateLink (endpoint service) | Documented gap | Exposes OTLP ingest NLB to monitored accounts; no Terraform resource yet |
| AWS EBS (gp3) | `gitops/manifests/nonproduction/karpenter/ec2nodeclass.yaml` | 100Gi root volume on Karpenter nodes; EBS CSI for PVCs |

---

## 8. Security Architecture and Risks

### IRSA scoping

The platform applies strict per-component IRSA scoping. Each LGTM backend has a dedicated IAM role in `terraform/modules/data/irsa.tf` that permits `s3:ListBucket`, `s3:GetBucketLocation`, `s3:GetObject`, `s3:PutObject`, and `s3:DeleteObject` on its own bucket only:

- Mimir role: `obs-nonprod-mimir-blocks-nonproduction` and `obs-nonprod-mimir-ruler-nonproduction`
- Loki role: `obs-nonprod-loki-chunks-nonproduction`
- Tempo role: `obs-nonprod-tempo-traces-nonproduction`

The ESO role (`terraform/modules/data/eso.tf`) is scoped to the Aurora master secret ARN and the `obs/*` Secrets Manager prefix. It cannot access secrets outside that prefix.

IRSA trust policies require both the `sub` condition (specific `system:serviceaccount:<namespace>:<sa-name>`) and the `aud` condition (`sts.amazonaws.com`). Both conditions must match for the role to be assumed, preventing namespace substitution attacks.

The OIDC provider created in `terraform/modules/eks/iam.tf` uses a thumbprint derived from the cluster's TLS certificate. This is the standard IRSA setup and was the AWS-recommended approach until EKS Pod Identity (GA Nov 2023). ADR-10 documents the migration target but the current codebase remains fully on IRSA.

### EKS Access Entries

The cluster uses authentication mode `API` with `bootstrap_cluster_creator_admin_permissions = false`. This means no implicit admin is granted to the creating principal; all human access requires an explicit Access Entry. The three tiers use AWS-managed access policies:

- `platform_admin`: `AmazonEKSClusterAdminPolicy` (cluster scope)
- `engineer`: `AmazonEKSEditPolicy` (cluster scope - see risk in section 6)
- `viewer`: `AmazonEKSViewPolicy` (cluster scope)

Access changes are Terraform-managed in `terraform/modules/k8s-access/main.tf` and go through Atlantis PR automation.

### Private networking

The API endpoint is private (`endpoint_public_access = false` in both environments). Operators reach it over VPN/PrivateLink per ADR-9. The architecture document recommends Tailscale or AWS Client VPN as the operator access mechanism; neither is provisioned by this repository.

The seven interface VPC endpoints (`ecr.api`, `ecr.dkr`, `sts`, `ec2`, `eks`, `sqs`, `elasticloadbalancing`) allow the private cluster to operate without outbound internet access for its core AWS API calls. The S3 gateway endpoint routes all S3 object traffic through the AWS backbone.

Public subnets exist only for NAT gateways. No internet-facing load balancers or public endpoints are provisioned for any LGTM component. Grafana and Headlamp sit behind an internal ALB; the OTLP ingest endpoint is a private NLB.

### Secret management

No static credentials appear in the repository. Three layers:

1. IRSA provides pod-level AWS credentials via OIDC token exchange. All LGTM, LB controller, ExternalDNS, cert-manager, and ESO access to AWS uses IRSA.
2. ESO syncs the Aurora master credential (managed by RDS Secrets Manager integration) and `obs/*` secrets into Kubernetes Secrets. Grafana reads the DB credential via `envFromSecret: grafana-db-credentials`.
3. The Grafana OIDC client secret is referenced as coming from `obs/grafana-oidc` in Secrets Manager, synced by ESO. The ExternalSecret manifest is described as shipping with the Grafana Application once the ClusterSecretStore exists; no manifest for this ExternalSecret appears in the repository.

The `grafana.ini` values file uses `$__env{username}` and `$__env{password}` to read credentials from the ESO-synced Kubernetes Secret, keeping credentials out of Helm values.

### IAM guardrails

The AWS provider's `default_tags` block in each environment root applies `Project = "observability-platform"`, `Environment`, and `ManagedBy = "terraform"` to all resources. Module-level tag-merge locals are explicitly prohibited by `AGENTS.md` and are not present in any module.

The Karpenter controller IRSA policy in `terraform/modules/eks/karpenter.tf` grants broad EC2 describe and create permissions (`ec2:Describe*`, `ec2:RunInstances`, `ec2:CreateFleet`) with no resource-level scoping. This is consistent with Karpenter's published IAM policy requirements but represents the widest IAM policy in the platform.

The Karpenter node IAM role attaches four AWS managed policies: `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly`, and `AmazonSSMManagedInstanceCore`. `AmazonSSMManagedInstanceCore` enables SSM Session Manager access to all Karpenter-provisioned nodes, which is intentional for operational access on a private cluster.

---

## 9. Infrastructure Analysis

### Module structure and blast-radius layers

The five Terraform modules are organized by descending blast radius and ascending change frequency. Each module is independently developed with its own `variables.tf`, `outputs.tf`, and provider version constraints. Modules do not declare provider configurations; environment roots own provider config, which allows module reuse without provider inheritance.

| Layer | Module | Files | Key resources | Change frequency |
|-------|--------|-------|---------------|-----------------|
| Network | `network` | `main.tf`, `endpoints.tf`, `variables.tf`, `outputs.tf` | VPC, 6 subnets (3 private, 3 public), 1-3 NAT gateways, 1 S3 gateway endpoint, 7 interface endpoints | Rarely; CIDR and endpoint list are stable |
| Compute | `eks` | `eks.tf`, `iam.tf`, `irsa-addons.tf`, `karpenter.tf`, `variables.tf`, `outputs.tf`, `versions.tf` | EKS cluster, OIDC provider, 4 core add-ons, bootstrap node group, Karpenter IAM+SQS+EventBridge | At Kubernetes version upgrades and Karpenter policy updates |
| State | `data` | `s3.tf`, `irsa.tf`, `grafana-db.tf`, `eso.tf`, `variables.tf`, `outputs.tf` | 4 S3 buckets, 3 component IRSA roles, 1 ESO IRSA role, Aurora cluster + instance(s) | At tenant onboarding (new buckets/roles) and retention changes |
| DNS | `dns` | `main.tf`, `variables.tf`, `outputs.tf` | 1 Route53 private hosted zone, 2 IRSA roles (ExternalDNS, cert-manager) | Rarely; zone name and roles are stable |
| Access | `k8s-access` | `main.tf`, `variables.tf`, `outputs.tf` | EKS Access Entries per tier | Frequently; human access changes per team rotation |

### State backend

State is stored in S3 (`obs-nonproduction-tf-state` and the production equivalent) using `use_lockfile = true` (requires Terraform >= 1.11). This writes a `.tflock` conditional-write object alongside the state file, replacing the DynamoDB lock table. One state file per environment, one state file per module within the environment. The lock mechanism prevents concurrent applies but does not prevent concurrent plans; Atlantis's project-level PR lock supplements the S3 lock to prevent concurrent plans within the PR workflow.

### Atlantis automation

`atlantis.yaml` defines two projects (`nonproduction`, `production`), one per environment. Configuration:

- `parallel_plan: true` (plans run in parallel when a PR touches both environments)
- `parallel_apply: false` (applies are serialized; a module change is applied to nonproduction before production can be applied)
- `apply_requirements: [approved, mergeable, undiverged]` (all three must be true before `atlantis apply` is accepted)
- Autoplan trigger: `*.tf`, `*.tfvars`, and `../../modules/**/*.tf` (a shared module change autoplans both environments)

The Atlantis server must run outside the clusters it manages. The `atlantis.yaml` comments and `docs/REFERENCE.md` specify ECS Fargate or a small EC2 instance in a management account. No Terraform for the Atlantis server itself is present in this repository.

### Karpenter node pools

Three node pools cover distinct workload categories. A single `EC2NodeClass` (named `default`) is shared by both Karpenter-managed pools:

- AMI: AL2023 `@latest` alias (always latest; no AMI pinning)
- Root volume: 100Gi gp3, encrypted
- Subnet and security group discovery: `karpenter.sh/discovery: obs-nonprod-cluster` tag, set by Terraform on private subnets and the cluster security group

The `system` pool is not defined as a Karpenter NodePool; system workloads (ArgoCD, Karpenter controller) use the Terraform-managed bootstrap node group with `observability.platform/pool: bootstrap` labels.

| Pool | Capacity type | Instance categories | Consolidation policy | Limits | Workloads |
|------|--------------|---------------------|---------------------|--------|-----------|
| stateful | On-Demand only | m, r (gen > 5) | WhenEmpty, 5m, max 1 node at a time | 128 CPU, 512Gi | Ingesters, compactors, Grafana |
| elastic | Spot + On-Demand fallback | m, c, r (gen > 5) | WhenEmptyOrUnderutilized, 1m | 256 CPU, 1024Gi | Queriers, distributors, OTel gateway |

The stateful pool uses `consolidationPolicy: WhenEmpty` (only empty nodes are consolidated) and a disruption budget of `nodes: "1"` (at most one node disrupted at a time). This is correct for protecting ingesters from voluntary disruption during version or AMI drift rollouts. The `karpenter.sh/do-not-disrupt` annotation is referenced in documentation (`docs/REFERENCE.md`) but not applied in the values files in the repository; it must be added per workload.

The elastic pool uses `consolidationPolicy: WhenEmptyOrUnderutilized` with a 1-minute `consolidateAfter` window. This aggressive consolidation is appropriate for stateless, restart-tolerant components and maximizes Spot cost savings.

The AL2023 `@latest` AMI alias means Karpenter will drift-replace nodes automatically when AWS publishes a new AL2023 AMI. This keeps nodes patched without manual intervention but may disrupt workloads if drift is not managed carefully. Stateful ingesters require graceful drain during AMI drift; the 1-node disruption budget on the stateful pool limits parallel replacements.

### Environment differences (nonproduction vs production)

| Aspect | Nonproduction | Production |
|--------|--------------|------------|
| NAT gateways | 1 (single-AZ) | 3 (one per AZ) |
| Bootstrap node group | 2 desired, 2 min, 4 max | 3 desired, 3 min, 5 max |
| Aurora instance count | 1 | 2 |
| Aurora deletion protection | false | true |
| Metrics retention (S3) | 90 days | 395 days (default, ~13 months) |
| Logs retention (S3) | 14 days | 30 days (default) |
| Traces retention (S3) | 7 days | 14 days (default) |
| KMS key for S3/Aurora | `null` (SSE-S3) | `null` (SSE-S3 by default; variable exists for SSE-KMS) |
| Mimir ingester replicas | 3 | 3 (same) |
| Loki ingester replicas | 3 | 3 (same) |
| Tempo ingester replicas | 3 | 3 (same) |

The `kms_key_arn` variable exists in `terraform/modules/data/variables.tf` and defaults to `null`. If set, it enables SSE-KMS on all four S3 buckets and on the Aurora cluster. Neither environment currently sets it; all encryption uses SSE-S3 (Amazon-managed keys).

---

*End of report*
