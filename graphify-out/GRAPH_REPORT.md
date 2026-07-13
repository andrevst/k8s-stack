# Graph Report - .  (2026-07-09)

## Corpus Check
- Corpus is ~24,586 words - fits in a single context window. You may not need a graph.

## Summary
- 109 nodes · 165 edges · 15 communities (11 shown, 4 thin omitted)
- Extraction: 94% EXTRACTED · 6% INFERRED · 0% AMBIGUOUS · INFERRED: 10 edges (avg confidence: 0.79)
- Token cost: 0 input · 0 output

## Community Hubs (Navigation)
- Terraform Delivery & ADRs
- LGTM Observability Stack
- Karpenter Node Pools
- Ingress, Certs & LB Controller
- Karpenter Sizing & FinOps
- Terraform Modules & Bootstrap
- ArgoCD App-of-Apps GitOps
- OTel Gateway & Sampling
- FinOps & Tenant Economics
- ArgoCD Core Patterns
- Headlamp UI
- Product Roadmap
- Stakeholders
- Metrics Server
- Cluster Identity

## God Nodes (most connected - your core abstractions)
1. `Architecture Document (arc42, LGTM on EKS)` - 17 edges
2. `Tempo Helm Values (nonproduction)` - 9 edges
3. `Loki (Log Aggregation)` - 8 edges
4. `Loki Helm Values (nonproduction)` - 8 edges
5. `Mimir Helm Values (nonproduction)` - 8 edges
6. `Observability Platform (LGTM on EKS) README` - 7 edges
7. `Multi-Tenancy Pattern (X-Scope-OrgID)` - 7 edges
8. `Mimir (Long-term Metrics Store)` - 7 edges
9. `Grafana (Query UI + Alerting)` - 7 edges
10. `stateful NodePool (nonproduction)` - 7 edges

## Surprising Connections (you probably didn't know these)
- `Guardrail: targetRevision HEAD + Hard Refresh` --rationale_for--> `Architecture Document (arc42, LGTM on EKS)`  [EXTRACTED]
  gitops/README.md → docs/ARCHITECTURE.md
- `GitOps README (ArgoCD App-of-Apps Layout)` --references--> `ADR-1: GitOps Engine (ArgoCD vs Flux)`  [EXTRACTED]
  gitops/README.md → docs/ARCHITECTURE.md
- `Guardrail: Explicit ArgoCD Destinations` --rationale_for--> `ADR-1: GitOps Engine (ArgoCD vs Flux)`  [EXTRACTED]
  gitops/README.md → docs/ARCHITECTURE.md
- `ArgoCD App: external-dns (nonproduction)` --conceptually_related_to--> `IRSA (IAM Roles for Service Accounts)`  [EXTRACTED]
  gitops/apps/nonproduction/external-dns.yaml → docs/ARCHITECTURE.md
- `ArgoCD App: loki (nonproduction)` --implements--> `Loki (Log Aggregation)`  [EXTRACTED]
  gitops/apps/nonproduction/loki.yaml → docs/ARCHITECTURE.md

## Import Cycles
- None detected.

## Hyperedges (group relationships)
- **LGTM Stack + S3 Storage + Multi-Tenancy: Core Platform Data Plane** — docs_architecture_mimir, docs_architecture_loki, docs_architecture_tempo, docs_architecture_s3_storage, docs_architecture_multitenancy [EXTRACTED 0.95]
- **ArgoCD App-of-Apps + Explicit Destinations Guardrail (ADR-1 pattern)** — docs_architecture_argocd, docs_architecture_app_of_apps, gitops_readme_explicit_destinations, gitops_readme_target_revision_head [EXTRACTED 0.95]
- **FinOps Tenant=Service Cost Allocation Flow (CUR + LGTM usage metrics + showback)** — docs_finops_cost_allocation, docs_scenario_notes_tenant_is_service, docs_finops_unit_economics, docs_finops_guardrails [INFERRED 0.85]
- **OTel Gateway fans out to LGTM backends (Mimir, Loki, Tempo)** — gitops_values_nonproduction_otel_gateway_otel_gateway_values, gitops_values_nonproduction_mimir_mimir_values, gitops_values_nonproduction_loki_loki_values, gitops_values_nonproduction_tempo_tempo_values [EXTRACTED 1.00]
- **Stateful LGTM ingesters and Grafana pin to stateful On-Demand NodePool** — gitops_manifests_nonproduction_karpenter_nodepool_stateful_stateful_nodepool, gitops_values_nonproduction_mimir_mimir_values, gitops_values_nonproduction_loki_loki_values, gitops_values_nonproduction_tempo_tempo_values, gitops_values_nonproduction_grafana_grafana_values [EXTRACTED 1.00]
- **App-of-Apps root orchestrates child apps within the observability-platform AppProject guardrail** — gitops_bootstrap_nonproduction_root_platform_root, gitops_bootstrap_nonproduction_project_observability_platform_project, gitops_apps_nonproduction_mimir_mimir_application, gitops_apps_nonproduction_otel_gateway_otel_gateway_application, gitops_apps_nonproduction_tempo_tempo_application [EXTRACTED 1.00]

## Communities (15 total, 4 thin omitted)

### Community 0 - "Terraform Delivery & ADRs"
Cohesion: 0.16
Nodes (18): PR-Driven Terraform Plan/Apply Pattern, Atlantis Repo Config (ADR-12), ADR-12: Terraform Delivery (Atlantis), ADR-6: Cluster Access (EKS Access Entries + IAM Identity Center), ADR-8: Infrastructure as Code (Terraform), ADR-9: Private Network Access (PrivateLink + Tailscale), Architecture Document (arc42, LGTM on EKS), EKS Access Entries (API Mode Cluster Access) (+10 more)

### Community 1 - "LGTM Observability Stack"
Cohesion: 0.21
Nodes (17): Alerting Architecture (Alertmanager + Grafana Alerting + Ruler), Cross-Signal Correlation (exemplars, trace-to-logs, span metrics), Elasticsearch Log Bridge (Fluentd/Fluent Bit transitional), External Secrets Operator, Grafana (Query UI + Alerting), Loki (Log Aggregation), Microservices Mode Rationale (split read/write scaling), Mimir (Long-term Metrics Store) (+9 more)

### Community 2 - "Karpenter Node Pools"
Cohesion: 0.25
Nodes (16): default EC2NodeClass (nonproduction), elastic NodePool (nonproduction), Elastic Pool Spot-First Cost Strategy, Stateful Pool On-Demand-Only Strategy, stateful NodePool (nonproduction), Grafana Helm Values (nonproduction), Grafana SSO via IAM Identity Center OIDC, Loki Helm Values (nonproduction) (+8 more)

### Community 3 - "Ingress, Certs & LB Controller"
Cohesion: 0.21
Nodes (13): AWS ACM (Edge TLS on ALB), ADR-10: In-Cluster AWS Auth (Pod Identity vs IRSA), ADR-3: Ingress and Gateway (AWS LB Controller), ADR-4: Certificates (Hybrid ACM + cert-manager), AWS Load Balancer Controller (ALB/NLB Edge), cert-manager (Internal TLS/mTLS), ExternalDNS (Route53 Record Management), IRSA (IAM Roles for Service Accounts) (+5 more)

### Community 4 - "Karpenter Sizing & FinOps"
Cohesion: 0.27
Nodes (10): ADR-11: Karpenter Operating Model (Self-managed vs EKS Auto Mode), ADR-5: Node Autoscaling (Karpenter), Grafana First-Init State Drift Risk, Karpenter Node Autoscaler, Node Pool Strategy (system/stateful/elastic), OpenCost (Kubernetes Cost Attribution), Single-Purpose Cluster Scope (Observability + Management Only), Self-Monitoring Risk: Who Watches the Watcher (+2 more)

### Community 5 - "Terraform Modules & Bootstrap"
Cohesion: 0.25
Nodes (8): Karpenter Helm Values (nonproduction), Atlantis Terraform Automation (ADR-12), Terraform Bootstrap Order, dns Terraform Module, eks Terraform Module, k8s-access Terraform Module, network Terraform Module, Terraform Layout and Bootstrap Guide

### Community 6 - "ArgoCD App-of-Apps GitOps"
Cohesion: 0.53
Nodes (6): Mimir ArgoCD Application (nonproduction), OTel Gateway ArgoCD Application (nonproduction), Tempo ArgoCD Application (nonproduction), AppProject Cluster Destination Guardrail (ADR-1), observability-platform AppProject (nonproduction), platform-root App-of-Apps (nonproduction)

### Community 7 - "OTel Gateway & Sampling"
Cohesion: 0.40
Nodes (5): ADOT (AWS Distro for OpenTelemetry), ADR-7: Telemetry Collector (OTel Collector + ADOT), OTel Collector Gateway (in-cluster), Tail-Based Sampling (Tempo Cost Control), Tenant Key Derivation at OTel Gateway (service.namespace + deployment.environment)

### Community 8 - "FinOps & Tenant Economics"
Cohesion: 0.40
Nodes (5): Cost Allocation: Tenant=Service Mapping, Observability Cost Ratio (Platform Cost / Estate Infra Cost), FinOps Operating Model (Inform/Optimize/Operate Loop), Observability Unit Economics ($/series, $/GB logs, $/Mspan), Tenant=Service Decision (not Team)

### Community 9 - "ArgoCD Core Patterns"
Cohesion: 0.83
Nodes (4): ADR-1: GitOps Engine (ArgoCD vs Flux), ArgoCD App-of-Apps Pattern, ArgoCD (GitOps Engine), Guardrail: Explicit ArgoCD Destinations

### Community 10 - "Headlamp UI"
Cohesion: 1.00
Nodes (3): ADR-2: Operator UI (Headlamp + k9s), Headlamp (Kubernetes Web UI), ArgoCD App: headlamp (nonproduction)

## Knowledge Gaps
- **17 isolated node(s):** `External Secrets Operator`, `EKS Access Entries (API Mode Cluster Access)`, `AWS ACM (Edge TLS on ALB)`, `ADOT (AWS Distro for OpenTelemetry)`, `OpenCost (Kubernetes Cost Attribution)` (+12 more)
  These have ≤1 connection - possible missing edges or undocumented components.
- **4 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `Architecture Document (arc42, LGTM on EKS)` connect `Terraform Delivery & ADRs` to `Ingress, Certs & LB Controller`, `Karpenter Sizing & FinOps`, `OTel Gateway & Sampling`, `ArgoCD Core Patterns`, `Headlamp UI`?**
  _High betweenness centrality (0.268) - this node is a cross-community bridge._
- **Why does `Multi-Tenancy Pattern (X-Scope-OrgID)` connect `LGTM Observability Stack` to `FinOps & Tenant Economics`, `OTel Gateway & Sampling`?**
  _High betweenness centrality (0.102) - this node is a cross-community bridge._
- **Why does `ADR-7: Telemetry Collector (OTel Collector + ADOT)` connect `OTel Gateway & Sampling` to `Terraform Delivery & ADRs`?**
  _High betweenness centrality (0.092) - this node is a cross-community bridge._
- **Are the 2 inferred relationships involving `Loki Helm Values (nonproduction)` (e.g. with `Mimir Helm Values (nonproduction)` and `Tempo Helm Values (nonproduction)`) actually correct?**
  _`Loki Helm Values (nonproduction)` has 2 INFERRED edges - model-reasoned connections that need verification._
- **What connects `Delivery Model: Terraform + ArgoCD Seam`, `PR-Driven Terraform Plan/Apply Pattern`, `External Secrets Operator` to the rest of the system?**
  _32 weakly-connected nodes found - possible documentation gaps or missing edges._