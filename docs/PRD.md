# PRD - Central Observability Platform (LGTM on EKS)

> Product Requirements Document for a centralized observability platform built on the Grafana LGTM stack (Loki, Grafana, Tempo, Mimir), running on Amazon EKS and monitoring a multi-account, multi-runtime application estate.

| Field | Value |
|-------|-------|
| Status | Draft for review |
| Version | 0.1 |
| Date | 2026-06-25 |
| Owner | DevOps / Platform Engineering |
| Companion doc | [ARCHITECTURE.md](./ARCHITECTURE.md) (arc42, decisions, diagrams) |
| Audience | Platform engineering, SRE, application teams, security, finance |

This PRD defines what to build and why. The architecture document defines how, including the tooling decisions and their trade-offs. Read the two together. Tool comparisons and decision records live in [ARCHITECTURE.md §9](./ARCHITECTURE.md#9-architecture-decisions).

---

## 1. Problem statement

The application estate spans multiple AWS accounts and several runtimes: ECS on Fargate, ECS Anywhere (on-premises and edge hosts), EC2, and Kubernetes clusters (EKS and self-managed kops on EC2). Telemetry is fragmented. Logs sit in Elasticsearch, metrics and traces are inconsistent across services, and there is no single place to correlate a metric spike with the logs and traces behind it.

The goal is one platform that ingests metrics, logs, and traces from every runtime and account, stores them durably and cost-effectively, and gives each team a correlated view across the three signals. The platform runs on EKS to use Kubernetes-native scaling, GitOps delivery, and the horizontally scalable microservices mode of the LGTM components.

## 2. Goals and non-goals

### Goals

- Single query surface (Grafana) across metrics, logs, and traces, with cross-signal correlation (exemplars, trace-to-logs, logs-to-trace).
- Ingest telemetry from ECS Fargate, ECS Anywhere, EC2, EKS, and kops clusters across separate AWS accounts, without exposing ingest endpoints to the public internet.
- OpenTelemetry as the default wire protocol (OTLP), with a clear migration path off Elasticsearch for logs.
- Multi-team tenancy: each team gets isolated data, quotas, and access, on shared infrastructure.
- Durable, tiered storage on S3 with per-signal retention and predictable cost.
- Declarative delivery: the whole platform is defined in Git (Terraform for AWS, Helm via GitOps for in-cluster).
- Production availability and horizontal scale from day one of the production phase, with a smaller POC as the first milestone.

### Non-goals

- This is not an APM vendor replacement evaluation. The decision to use LGTM is made.
- No migration of the monitored applications themselves. The platform observes them where they run.
- No public SaaS exposure. The platform serves internal teams over private networks and SSO.
- Profiling (Pyroscope) and synthetic monitoring (k6) are out of scope for the initial phases. They are noted as future extensions, since the stack supports them.

## 3. Stakeholders and personas

| Persona | Needs from the platform |
|---------|-------------------------|
| Application engineer | Find logs, metrics, and traces for their own service quickly; build dashboards; set alerts. Scoped to their team's tenant. |
| SRE / on-call | Correlate across signals during incidents; trustworthy alerting; fast queries under load. |
| Platform / DevOps engineer | Operate the stack: capacity, upgrades, ingest pipelines, GitOps, IaC, cost control. |
| Security | Enforce least-privilege access, private networking, audit, tenant isolation, no public ingest. |
| Finance / FinOps | Predictable storage and compute cost, per-tenant cost visibility, retention tiering. |
| Team lead / manager | Service-level dashboards and SLOs for owned services. |

## 4. Scope

### In scope

- Central EKS cluster running the LGTM stack in horizontally scalable (microservices) mode.
- Telemetry collection agents at the edges: OpenTelemetry Collector (and the AWS Distro, ADOT) at ECS/EC2/on-prem sources, plus log shippers (Fluent Bit / Fluentd) for the Elasticsearch transition.
- Cross-account, private ingest path (no public OTLP endpoints).
- Multi-tenant configuration across Mimir, Loki, and Tempo, plus Grafana access model.
- Alerting (Grafana Alerting and/or Mimir/Loki ruler) and notification routing.
- IaC for AWS resources and GitOps for in-cluster workloads.
- Cluster access model, ingress, certificates, autoscaling, and operator tooling.

### Out of scope (initial phases)

- Continuous profiling and frontend/RUM.
- Long-term archival beyond the defined retention tiers.
- Automatic instrumentation rollout across every application (the platform accepts OTLP; instrumentation is each team's responsibility, with guidance provided).

## 5. Functional requirements

| ID | Requirement |
|----|-------------|
| FR-1 | Accept metrics via Prometheus remote-write and OTLP; store in Mimir on S3. |
| FR-2 | Accept logs via OTLP and Loki push; store in Loki on S3. Provide a path to migrate existing Elasticsearch logs. |
| FR-3 | Accept traces via OTLP; store in Tempo on S3. |
| FR-4 | Grafana as the single query and dashboard UI, with datasources for Mimir, Loki, and Tempo. |
| FR-5 | Cross-signal correlation: exemplars (metric to trace), trace-to-logs, logs-to-trace, span metrics. |
| FR-6 | Per-tenant isolation using the `X-Scope-OrgID` header across Mimir, Loki, and Tempo. |
| FR-7 | Per-tenant limits: ingestion rate, series/stream cardinality, query limits, retention. |
| FR-8 | Alerting with rules managed in Git, routed to Slack/PagerDuty/email or equivalent. |
| FR-9 | Collect telemetry from ECS Fargate (sidecar or gateway), ECS Anywhere, EC2, EKS, and kops. |
| FR-10 | Ingest endpoints reachable only from private networks and trusted accounts. |
| FR-11 | Grafana access via SSO (IAM Identity Center / OIDC) with team-scoped permissions. |
| FR-12 | Dashboards and datasources provisioned declaratively, not click-ops. |

## 6. Non-functional requirements

| ID | Category | Requirement |
|----|----------|-------------|
| NFR-1 | Scale | Production target sized for multi-team load. POC starts small with a documented scale-up path (see ARCHITECTURE §4 and §10). |
| NFR-2 | Availability | LGTM read/write paths and Grafana run with multiple replicas across AZs. No single-AZ dependency for the query path. |
| NFR-3 | Durability | All long-term data on S3 with versioning and lifecycle policies. No telemetry stored only on node-local or single-PVC storage. |
| NFR-4 | Retention | Per-signal, per-tenant retention tiers (for example metrics 13 months, logs 30 days, traces 14 days; tunable per tenant). |
| NFR-5 | Security | IRSA for all AWS access (no static keys). Private ingest. SSO for human access. Tenant isolation enforced server-side. |
| NFR-6 | Cost | Per-tenant cost visibility. S3 lifecycle tiering. Spot capacity for stateless/elastic components where safe. |
| NFR-7 | Operability | GitOps-driven delivery, declarative config, reproducible from Git plus Terraform. Documented runbooks. |
| NFR-8 | Performance | Query latency targets defined per signal (see ARCHITECTURE §10 quality scenarios). |
| NFR-9 | Portability | Avoid hard coupling to a single managed service where an open component keeps the design portable (see ADRs on cert-manager vs ACM, OTel vs vendor agents). |

## 7. Telemetry sources and volume assumptions

Concrete numbers are placeholders to be confirmed during the POC. They drive sizing in ARCHITECTURE §10.

| Source | Runtime | Collection method | Signals |
|--------|---------|-------------------|---------|
| Application services | ECS Fargate | ADOT/OTel sidecar or per-cluster gateway, OTLP export | metrics, logs, traces |
| Application services | ECS Anywhere (on-prem/edge) | OTel Collector agent on host, OTLP over private link | metrics, logs, traces |
| Services and daemons | EC2 | OTel Collector agent (systemd), node metrics | metrics, logs, traces |
| Kubernetes workloads | EKS, kops on EC2 | OTel Collector / Alloy DaemonSet + kube-state-metrics | metrics, logs, traces |
| Existing logs | Elasticsearch | Fluentd/Fluent Bit bridge during migration | logs |

Initial sizing assumptions to validate: active series, log ingest GB/day, trace spans/sec, and tenant count. Record measured values in the POC and feed them into the production sizing in ARCHITECTURE §10.

## 8. Success metrics and acceptance criteria

### POC acceptance (Milestone 1)

- One non-production EKS cluster runs Mimir, Loki, Tempo, and Grafana, all backed by S3 via IRSA.
- At least one ECS Fargate service and one EC2 host send OTLP through the private path; data is queryable in Grafana.
- A metric exemplar links to a trace, and a trace links to its logs, in the Grafana UI.
- Two tenants are isolated: tenant A cannot query tenant B's data.
- The entire cluster state is reproducible from Git plus `terraform apply`.

### Production acceptance (Milestone 3)

- Multi-AZ, multi-replica LGTM with no single point of failure on the query path.
- Cross-account ingest from at least two monitored accounts over a private (non-internet) path.
- Per-tenant limits and retention enforced and observable.
- SSO-based Grafana access with team-scoped permissions.
- Alerting rules in Git, firing to the configured notification channels.
- Runbooks for upgrade, capacity, and tenant onboarding exist and are tested.

## 9. Constraints and assumptions

- Cloud is AWS. No multi-cloud requirement, though portability is preferred where cheap to keep (NFR-9).
- The platform runs on EKS by decision. Monitored workloads stay where they are.
- Delivery is GitOps plus Terraform. No click-ops for platform state.
- Human access is via SSO. Service access is via IRSA.
- The team has prior operational experience running a multi-cluster EKS platform with Kong, Karpenter, cert-manager, and ArgoCD; lessons from that platform are carried into the decisions (see ARCHITECTURE §11).

## 10. Risks (summary)

Full risk register with mitigations is in [ARCHITECTURE §11](./ARCHITECTURE.md#11-risks-and-technical-debt). Top risks:

- High-cardinality metrics blowing up Mimir cost and query latency.
- GitOps mis-targeting a cluster when destinations are implicit (lesson from the prior platform).
- Stateful component state drift (for example Grafana reading its admin secret only on first init).
- Cross-account network path complexity (PrivateLink vs peering vs Transit Gateway).
- Ingress controller choice given the ingress-nginx project retirement in March 2026.

## 11. Phased roadmap

| Phase | Milestone | Outcome |
|-------|-----------|---------|
| 0 | Decisions | This PRD plus ARCHITECTURE approved; ADRs accepted. |
| 1 | POC | Single non-prod cluster, S3-backed LGTM, two tenants, one ingest path proven, correlation working. |
| 2 | Hardening | Multi-AZ, autoscaling, GitOps, SSO, alerting, private cross-account ingest from one account. |
| 3 | Production | Multi-team tenancy at scale, multi-account ingest, retention tiers, runbooks, cost visibility. |
| 4 (future) | Extensions | Profiling (Pyroscope), synthetic checks, broader auto-instrumentation. |

## 12. Open decisions

These are resolved with recommendations in the architecture decision records. The PRD lists them so reviewers know where the choices are made.

| Decision | Where |
|----------|-------|
| GitOps engine: ArgoCD vs Flux | ARCHITECTURE ADR-1 |
| Operator UI: Headlamp vs k9s vs Lens | ARCHITECTURE ADR-2 |
| Ingress / gateway: AWS LB Controller vs Kong vs Traefik vs Gateway API | ARCHITECTURE ADR-3 |
| Certificates: cert-manager + Let's Encrypt vs ACM | ARCHITECTURE ADR-4 |
| Node autoscaling: Karpenter vs Cluster Autoscaler vs EKS Auto Mode | ARCHITECTURE ADR-5 |
| Cluster access: EKS Access Entries + IAM Identity Center vs aws-auth | ARCHITECTURE ADR-6 |
| Collector: OpenTelemetry Collector vs Grafana Alloy vs ADOT | ARCHITECTURE ADR-7 |
| IaC structure: terraform-aws-eks module, remote state, Terragrunt | ARCHITECTURE ADR-8 |
| Private access: PrivateLink vs peering/TGW; Tailscale vs Client VPN | ARCHITECTURE ADR-9 |
| Terraform delivery: Atlantis vs CI pipelines vs TFC | ARCHITECTURE ADR-12 |
