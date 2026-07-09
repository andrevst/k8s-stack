# Architecture - Central Observability Platform (LGTM on EKS)

> arc42 architecture for the centralized observability platform defined in [PRD.md](./PRD.md). This document covers the solution structure, runtime and deployment views, cross-cutting concepts, and the architecture decisions with tool comparisons and recommendations.

| Field | Value |
|-------|-------|
| Status | Draft for review |
| Version | 0.1 |
| Date | 2026-06-25 |
| Template | arc42 |
| Companion doc | [PRD.md](./PRD.md) |

## Table of contents

1. [Introduction and Goals](#1-introduction-and-goals)
2. [Architecture Constraints](#2-architecture-constraints)
3. [Context and Scope](#3-context-and-scope)
4. [Solution Strategy](#4-solution-strategy)
5. [Building Block View](#5-building-block-view)
6. [Runtime View](#6-runtime-view)
7. [Deployment View](#7-deployment-view)
8. [Cross-cutting Concepts](#8-cross-cutting-concepts)
9. [Architecture Decisions](#9-architecture-decisions)
10. [Quality Requirements](#10-quality-requirements)
11. [Risks and Technical Debt](#11-risks-and-technical-debt)
12. [Glossary](#12-glossary)
13. [References](#13-references)

---

## 1. Introduction and Goals

The platform provides one place to store and query metrics, logs, and traces for an application estate that spans multiple AWS accounts and runtimes (ECS Fargate, ECS Anywhere, EC2, EKS, kops on EC2). It runs the Grafana LGTM stack on Amazon EKS.

The driving requirements, in priority order:

1. Correlated query across the three signals in a single UI (Grafana).
2. Private, cross-account ingest using OpenTelemetry as the default protocol.
3. Multi-team tenancy on shared infrastructure with server-side isolation.
4. Durable, tiered S3 storage with predictable cost.
5. Declarative delivery: Terraform for AWS, GitOps for in-cluster.

Quality goals are detailed in [§10](#10-quality-requirements). The top three are availability of the query path, tenant isolation, and operability through GitOps.

### Stakeholders

See [PRD §3](./PRD.md#3-stakeholders-and-personas). The architecture serves application engineers, SRE/on-call, platform engineers, security, and FinOps.

## 2. Architecture Constraints

| Constraint | Effect on architecture |
|-----------|------------------------|
| Cloud is AWS | Use S3 for object storage, IRSA for access, ALB/NLB for load balancing, Route53 for DNS. |
| Platform runs on EKS | LGTM deployed in microservices mode via Helm; Kubernetes-native scaling and scheduling. |
| Monitored workloads stay in place | Collection happens at the edge (ECS/EC2/on-prem/other clusters), not by moving workloads. |
| Delivery is GitOps + Terraform | No click-ops for platform state. Everything reproducible from Git plus `terraform apply`. |
| Human access via SSO, service access via IRSA | No static AWS keys. No shared Grafana logins for humans. |
| No public ingest | OTLP and push endpoints reachable only over private networking. |
| Prior multi-cluster EKS operating experience | Carry forward what worked (ArgoCD, Karpenter, cert-manager, Helm) and fix what did not (see [§11](#11-risks-and-technical-debt)). |
| ingress-nginx retirement (March 2026) | Do not standardize new ingress on the community ingress-nginx controller. See [ADR-3](#adr-3-ingress-and-gateway). |

## 3. Context and Scope

### Business context

The platform is an internal service. Its users are engineering teams; its inputs are telemetry streams from applications; its outputs are dashboards, query results, and alerts.

### Technical context

```mermaid
flowchart TB
  subgraph monitored["Monitored AWS accounts and edges"]
    ecs["ECS Fargate services"]
    ecsa["ECS Anywhere hosts (on-prem/edge)"]
    ec2["EC2 instances"]
    eks["EKS / kops clusters"]
    es["Existing Elasticsearch (logs, transitional)"]
  end

  subgraph collectors["Collection tier (at the edge)"]
    otel["OTel Collector / ADOT agents"]
    fb["Fluent Bit / Fluentd (ES bridge)"]
  end

  subgraph platform["Observability account - central EKS"]
    gw["OTel gateway + distributor endpoints"]
    lgtm["Mimir / Loki / Tempo"]
    graf["Grafana"]
  end

  s3["S3 (metrics / logs / traces buckets)"]
  users["Engineers, SRE, on-call (SSO)"]
  notify["Slack / PagerDuty / email"]

  ecs --> otel
  ecsa --> otel
  ec2 --> otel
  eks --> otel
  es --> fb
  otel -->|OTLP / remote-write over PrivateLink| gw
  fb -->|Loki push| gw
  gw --> lgtm
  lgtm --> s3
  graf --> lgtm
  users -->|HTTPS via SSO| graf
  lgtm -->|alerts| notify
```

### Scope boundary

In scope: the central EKS cluster, the LGTM components, the collection tier, the private ingest path, tenancy, GitOps, and IaC. Out of scope: the monitored applications, their instrumentation code (guidance only), and SaaS exposure. See [PRD §4](./PRD.md#4-scope).

## 4. Solution Strategy

| Goal | Strategy |
|------|----------|
| Single correlated query surface | Grafana with Mimir, Loki, Tempo datasources; exemplars, trace-to-logs, span metrics enabled. |
| Scale and HA | Run each LGTM backend in microservices mode (split read/write paths), multi-replica across AZs, S3 for state. |
| Private cross-account ingest | OTel/ADOT agents at sources export to a private NLB/PrivateLink endpoint fronting an in-cluster OTel gateway; IAM-based auth, per-tenant `X-Scope-OrgID`. |
| Multi-tenancy | `auth_enabled: true` on Mimir/Loki/Tempo; one tenant per team; per-tenant limits and retention; Grafana orgs/folders scoped per team. |
| Durable tiered storage | One S3 bucket per signal, lifecycle policies for tiering and expiry, access via IRSA. |
| Declarative delivery | Terraform for the cluster and AWS resources; ArgoCD app-of-apps for in-cluster Helm releases. |
| Elastic compute, cost control | Karpenter node pools; Spot for stateless/elastic components, On-Demand for stateful ingesters/compactors. |
| Secure human access | EKS Access Entries in API mode mapped to IAM Identity Center groups; Grafana behind SSO on a private ALB. |

The component choices and their alternatives are recorded as decisions in [§9](#9-architecture-decisions).

## 5. Building Block View

### Level 1 - platform decomposition

```mermaid
flowchart TB
  subgraph edge["Collection tier"]
    A1["OTel Collector (agent mode)"]
    A2["ADOT on ECS/EC2"]
    A3["Fluent Bit / Fluentd"]
  end

  subgraph cluster["Central EKS cluster"]
    GW["OTel Collector (gateway mode)"]
    subgraph mimir["Mimir"]
      MD["distributor"]; MI["ingester"]; MQ["querier/query-frontend"]; MC["compactor"]; MR["ruler"]
    end
    subgraph loki["Loki"]
      LD["distributor"]; LI["ingester"]; LQ["querier/query-frontend"]; LC["compactor"]; LR["ruler"]
    end
    subgraph tempo["Tempo"]
      TD["distributor"]; TI["ingester"]; TQ["querier/query-frontend"]; TC["compactor"]; MG["metrics-generator"]
    end
    G["Grafana"]
    PLAT["Platform add-ons: ArgoCD, Karpenter, cert-manager, AWS LB Controller, ExternalDNS, External Secrets"]
  end

  S3M[("S3 metrics")]; S3L[("S3 logs")]; S3T[("S3 traces")]

  A1 --> GW; A2 --> GW; A3 --> LD
  GW --> MD; GW --> LD; GW --> TD
  MI --> S3M; MC --> S3M; MQ --> S3M
  LI --> S3L; LC --> S3L; LQ --> S3L
  TI --> S3T; TC --> S3T; TQ --> S3T
  G --> MQ; G --> LQ; G --> TQ
  MG --> MD
```

### Building blocks

| Block | Responsibility | Notes |
|-------|----------------|-------|
| OTel Collector (gateway) | Receive OTLP, batch, route, enforce tenant header, fan out to backends | In-cluster, horizontally scaled, stateless |
| Mimir | Long-term metrics (Prometheus-compatible) on S3 | distributor/ingester/querier/compactor/ruler split |
| Loki | Log aggregation on S3, label-indexed | read/write path split, TSDB index |
| Tempo | Trace storage on S3; metrics-generator emits span metrics and service graphs | exemplar and trace-to-logs source |
| Grafana | Query UI, dashboards, alerting, SSO | datasources provisioned from Git; state in external DB |
| Platform add-ons | GitOps, autoscaling, certificates, ingress, DNS, secrets | one ArgoCD app per add-on |

### Why microservices mode

Monolithic/single-binary mode is simpler but couples read and write scaling and limits HA. For production multi-team load, the read path (queries, dashboards, alert evaluation) and write path (ingest) scale on different curves. Microservices mode lets ingesters, queriers, and compactors scale independently and tolerate AZ loss. The POC may start in a smaller footprint (single-binary or `lgtm-distributed` defaults) and grow; the production target is the distributed charts (`mimir-distributed`, `loki` distributed, `tempo-distributed`).

## 6. Runtime View

### 6.1 Metrics ingest and query

```mermaid
sequenceDiagram
  participant App as App (source account)
  participant OTel as OTel agent
  participant NLB as Private NLB / PrivateLink
  participant GW as OTel gateway (EKS)
  participant Dist as Mimir distributor
  participant Ing as Mimir ingester
  participant S3 as S3 metrics
  participant QF as Query frontend
  participant Graf as Grafana

  App->>OTel: metrics (OTLP)
  OTel->>NLB: OTLP/gRPC (TLS), X-Scope-OrgID=team-a
  NLB->>GW: forward
  GW->>Dist: remote-write
  Dist->>Ing: replicate (RF=3)
  Ing-->>S3: flush blocks
  Graf->>QF: PromQL (tenant team-a)
  QF->>Ing: recent series
  QF->>S3: historical blocks
  QF-->>Graf: result
```

### 6.2 Logs migration from Elasticsearch

During the transition, Fluentd/Fluent Bit reads from existing sources and pushes to Loki, so teams keep their logs queryable while instrumentation moves to OTLP. Dual-write is acceptable during cutover; the bridge is decommissioned per team once OTLP log export is in place.

```mermaid
flowchart LR
  src["Log sources"] --> es["Elasticsearch (existing)"]
  src --> fb["Fluent Bit"]
  es -. "transitional read" .-> ff["Fluentd ES input"]
  fb --> ld["Loki distributor"]
  ff --> ld
  ld --> s3l[("S3 logs")]
```

### 6.3 Cross-signal correlation

A query in Grafana follows: metric panel shows an exemplar (trace ID) -> click opens the trace in Tempo -> trace span links to its logs in Loki via shared `trace_id`. Tempo's metrics-generator produces span metrics and service graphs into Mimir, so RED metrics exist even for services that only emit traces. This requires consistent resource attributes (`service.name`, `trace_id`) set by the OTel SDKs at the source.

### 6.4 Alerting

```mermaid
flowchart LR
  rules["Alert rules in Git"] --> argo["ArgoCD"]
  argo --> ruler["Mimir/Loki ruler + Grafana Alerting"]
  ruler --> am["Alertmanager"]
  am --> slack["Slack"]; am --> pd["PagerDuty"]; am --> email["Email"]
```

Recording and alerting rules live in Git and reconcile through ArgoCD. Grafana Alerting handles UI-managed alerts; the Mimir/Loki ruler handles high-volume, code-managed rules. Both route through Alertmanager.

## 7. Deployment View

### 7.1 Network and account layout

```mermaid
flowchart TB
  subgraph obsacct["Observability account"]
    subgraph vpc["VPC"]
      subgraph pub["Public subnets"]
        albpub["Internal ALB (Grafana, SSO-gated)"]
      end
      subgraph priv["Private subnets (multi-AZ)"]
        subgraph eksc["EKS cluster"]
          ng_sys["System node pool (On-Demand)"]
          ng_state["Stateful node pool (On-Demand): ingesters, compactors"]
          ng_elastic["Elastic node pool (Spot): queriers, gateway, distributors"]
        end
        nlb["Private NLB / VPC endpoint service (OTLP ingest)"]
      end
    end
    s3[("S3 buckets via gateway endpoint")]
    r53["Route53 private hosted zone obs.internal"]
  end

  subgraph srcacct["Monitored accounts"]
    srcvpc["Source VPCs (ECS/EC2/EKS)"]
  end

  srcvpc -->|PrivateLink to endpoint service| nlb
  nlb --> eksc
  albpub --> eksc
  eksc --> s3
  r53 -. resolves .- albpub
  r53 -. resolves .- nlb
```

Notes on the diagram boundaries:

- The OTLP ingest path never traverses the public internet. Monitored accounts reach the cluster through an AWS PrivateLink endpoint service backed by a private NLB. ECS Anywhere and on-prem hosts reach it over the existing Direct Connect/VPN into a connected VPC. See [ADR-9](#adr-9-private-network-access).
- Grafana sits behind an internal ALB (private subnets reachable from the corporate network/VPN), gated by SSO. It is not an internet-facing ALB.
- S3 is reached through a VPC gateway endpoint, keeping object traffic on the AWS backbone.

### 7.2 Node pools (Karpenter)

| Pool | Capacity type | Workloads | Rationale |
|------|---------------|-----------|-----------|
| system | On-Demand | ArgoCD, controllers, CoreDNS, Karpenter itself | Stability; controllers should not run on Spot |
| stateful | On-Demand | Ingesters, compactors, Grafana | Eviction of an ingester risks recent unflushed data; avoid Spot interruptions |
| elastic | Spot (On-Demand fallback) | Queriers, query-frontends, OTel gateway, distributors | Stateless, restart-tolerant; biggest cost lever |

Ingesters use PodDisruptionBudgets and graceful shutdown so blocks flush to S3 before termination. Stateful components stay off Spot to protect the write path.

### 7.3 Storage layout

| Signal | S3 bucket | Lifecycle |
|--------|-----------|-----------|
| Metrics | `obs-mimir-blocks-<env>` | transition to IA after 30 days, expire per tenant retention (default 13 months) |
| Logs | `obs-loki-chunks-<env>` | expire per tenant retention (default 30 days) |
| Traces | `obs-tempo-traces-<env>` | expire per tenant retention (default 14 days) |
| Ruler/config | `obs-mimir-ruler-<env>` | versioned, no expiry |

All buckets: versioning on, public access blocked, SSE-KMS, access via IRSA roles scoped per component.

## 8. Cross-cutting Concepts

### 8.1 Multi-tenancy

Mimir, Loki, and Tempo share the same tenancy model: requests carry `X-Scope-OrgID`, and `auth_enabled: true` rejects requests without it. One tenant per team. The OTel gateway sets the header based on the authenticated source, so a misconfigured agent cannot write into another team's tenant. Per-tenant overrides set ingestion rate, max series/streams, query limits, and retention. Grafana maps each team to an org or a folder tree with datasources pinned to that tenant.

### 8.2 Identity and access

- Service to AWS: IRSA (IAM Roles for Service Accounts). No static keys anywhere. Each LGTM component gets a role scoped to its bucket and prefix. Migration note: EKS Pod Identity is the newer alternative to IRSA and is worth evaluating, but IRSA remains the broadly supported default.
- Human to cluster: EKS Access Entries in API mode, mapped to IAM Identity Center groups. See [ADR-6](#adr-6-cluster-access).
- Human to Grafana: SSO via OIDC/IAM Identity Center; team-scoped roles; no shared admin login.

### 8.3 TLS and certificates

Edge (internal ALB for Grafana) terminates TLS with an ACM certificate (auto-renewing, zero-ops). In-cluster and internal service certificates (`*.obs.internal`, mTLS between components if enabled) use cert-manager with a Route53 DNS-01 issuer. This hybrid keeps the public-facing edge simple while retaining portable, cluster-managed certs internally. See [ADR-4](#adr-4-certificates).

### 8.4 GitOps and configuration

ArgoCD runs an app-of-apps: one root Application points at a Git path that contains one child Application per platform component (Mimir, Loki, Tempo, Grafana, and each add-on). Helm values live in Git per environment. A critical guardrail from prior operating experience: ArgoCD Application destinations must be explicit and unambiguous, because an in-cluster destination (`server: https://kubernetes.default.svc`) makes the target cluster depend on which ArgoCD instance applied the manifest, not on anything in Git. See [§11](#11-risks-and-technical-debt) and [ADR-1](#adr-1-gitops-engine).

### 8.5 Stateful config drift

Grafana reads its admin credential only on first initialization; once its database exists, later secret changes have no effect without a database-level reset. The lesson: treat Grafana state as data, not config. Back Grafana with an external database (RDS/Aurora Postgres), provision dashboards and datasources declaratively from Git (so they are reproducible), and manage the admin path through SSO rather than relying on rotating a Kubernetes secret. This applies to any component that persists initialization state.

### 8.6 Secrets

External Secrets Operator syncs from AWS Secrets Manager / SSM Parameter Store into Kubernetes secrets. No plaintext secrets in Git. IRSA covers AWS access; ESO covers third-party tokens (Slack, PagerDuty, OIDC client secrets).

### 8.7 Cost control

S3 lifecycle tiering, per-tenant retention, Spot for elastic components, Karpenter consolidation, and per-tenant usage metrics (Mimir/Loki/Tempo expose per-tenant ingest and series). FinOps gets a Grafana dashboard of cost drivers: active series, log GB/day, trace spans/sec, and S3 storage per bucket.

## 9. Architecture Decisions

Each ADR states the context, the options with a comparison table, the recommendation, and the consequences. Recommendations are opinionated defaults for this platform; they are meant to be challenged in review.

### ADR-1 Decision summary

| ADR | Decision area | Recommendation |
|-----|---------------|----------------|
| ADR-1 | GitOps engine | ArgoCD (app-of-apps), with explicit destinations |
| ADR-2 | Operator UI | Headlamp (web, team-wide) + k9s (operators); drop Lens |
| ADR-3 | Ingress/gateway | AWS Load Balancer Controller (ALB/NLB) as the edge; Gateway API via Envoy Gateway when L7 routing grows; Kong only if full API management is needed |
| ADR-4 | Certificates | Hybrid: ACM at the public ALB edge, cert-manager + Route53 DNS-01 internally |
| ADR-5 | Node autoscaling | Karpenter; consider EKS Auto Mode for managed Karpenter |
| ADR-6 | Cluster access | EKS Access Entries (API mode) + IAM Identity Center; aws-auth only for legacy interop |
| ADR-7 | Collector | OpenTelemetry Collector (gateway in-cluster, agents at edge); ADOT at AWS sources; Alloy acceptable for Grafana-native edges |
| ADR-8 | IaC | Hand-rolled native EKS resources (community `terraform-aws-eks` module as alternative) + S3 remote state with native locking (no DynamoDB); add Terragrunt when multi-env pain is real |
| ADR-10 | In-cluster AWS auth | EKS Pod Identity as the default for new workloads; IRSA retained where charts/tools require it |
| ADR-11 | Karpenter operating model | Self-managed Karpenter for the POC; EKS Auto Mode as the managed alternative to evaluate |
| ADR-9 | Private access | PrivateLink for cross-account ingest; Tailscale or AWS Client VPN for operator access |
| ADR-12 | Terraform delivery | Atlantis: PR-driven plan/apply, one project per environment, server outside the managed clusters |

---

### ADR-1 GitOps engine

Context: the platform is delivered by GitOps. The team has prior ArgoCD experience.

| Criterion | ArgoCD | Flux CD |
|-----------|--------|---------|
| Model | Hub-and-spoke, central app platform with UI | Modular controllers per cluster, GitOps Toolkit |
| UI | Strong web dashboard, single pane of glass | No first-party UI (pair with Headlamp/Capacitor) |
| Multi-cluster | ApplicationSet + app-of-apps; one instance manages many | Per-cluster controllers; lighter blast radius |
| Security trade-off | Central instance holds credentials for managed clusters (larger blast radius) | Avoids central credential concentration |
| Adoption | ~45% of GitOps users; AWS-aligned | ~11%; Microsoft-aligned |
| Maturity | CNCF graduated | CNCF graduated |
| Best for | Teams that value a UI and fast onboarding | Teams that value composability and image automation |

Recommendation: ArgoCD. It carries forward existing operating knowledge, gives application teams a UI for a multi-team platform, and the app-of-apps pattern fits the per-component layout. Mitigate the central blast-radius concern by running ArgoCD in-cluster (it manages only its own cluster in the POC) and hardening its RBAC.

Consequences: keep ArgoCD Application destinations explicit. The prior platform had an incident where an in-cluster destination plus a manual apply to the wrong ArgoCD rendered an entire app tree into the wrong cluster. Standardize on explicit `destination.name`/`server` and forbid manual `kubectl apply` of Applications. Also force `revision: HEAD` and a hard refresh in any sync automation, because trusting ArgoCD's cached status caused stale "Synced" reports that masked failed rollouts on the prior platform.

Sources: [DEV: ArgoCD vs FluxCD 2026](https://dev.to/mechcloud_academy/the-gitops-standard-in-2026-a-comparative-research-analysis-of-argocd-and-fluxcd-46d8), [Northflank: Flux vs Argo CD](https://northflank.com/blog/flux-vs-argo-cd), [Tasrie: ArgoCD vs Flux in production](https://tasrieit.com/blog/argocd-vs-flux-gitops-comparison-2026).

---

### ADR-2 Operator UI

Context: operators and teams need a way to inspect cluster state beyond `kubectl`.

| Criterion | Headlamp | k9s | Lens |
|-----------|----------|-----|------|
| Interface | Web UI (and desktop) | Terminal TUI | Desktop app |
| Multi-user/team | Yes, can be served centrally | No, per-engineer, single cluster at a time | Per-engineer desktop |
| License | Open source, CNCF Sandbox | Open source | Open-source version retired; now paid (Mirantis) |
| Strength | Modern web replacement for the K8s Dashboard, plugin model, SIG-UI recommended | Fastest keyboard-driven kubectl for power users | Mature IDE feel, but paid and desktop-only |
| Fit here | Team-wide read/operate UI behind SSO | Operator daily driver | Not recommended (cost, retirement of OSS) |

Recommendation: Headlamp as the team-facing web UI (served behind SSO, mapped to EKS Access Entries), and k9s as the operator daily driver. Drop Lens: the open-source path is retired and the product is now paid and desktop-only, which does not fit a shared multi-team platform.

Consequences: Headlamp needs the same SSO and RBAC wiring as Grafana. k9s relies on local kubeconfig; keep named kubeconfigs per cluster to avoid operating against the wrong cluster (a discipline carried from prior experience).

Sources: [Bytebase: top open-source K8s dashboards 2026](https://www.bytebase.com/blog/top-open-source-kubernetes-dashboard/), [k8studio: OpenLens alternatives 2026](https://k8studio.io/blogs/openlens-alternatives-2026/), [SRExpert: Lens alternatives 2026](https://srexpert.cloud/blog/best-lens-alternatives-kubernetes-2026).

---

### ADR-3 Ingress and gateway

Context: the cluster exposes Grafana/Headlamp (HTTPS, internal) and an OTLP ingest endpoint (gRPC/HTTP, private). It does not need full API-gateway features (rate-limit plans, API keys, monetization). A key external fact: the community ingress-nginx controller is retired as of March 2026, with no further security updates, so it is not a candidate for new platforms.

| Criterion | AWS Load Balancer Controller (ALB/NLB) | Kong | Traefik | Envoy Gateway (Gateway API) |
|-----------|----------------------------------------|------|---------|------------------------------|
| Model | Provisions AWS ALB/NLB from Ingress/Gateway resources | Full API gateway on NGINX, large plugin set | Cloud-native Go proxy, strong Gateway API support | Gateway API reference data plane on Envoy |
| AWS integration | Native (ACM, WAF, target groups, IRSA) | Runs in-cluster, needs its own LB in front | In-cluster, needs LB in front | In-cluster, needs LB in front |
| API-management features | None (delegate to app) | Extensive (auth, rate-limit, transforms) | Moderate | Routing-focused |
| Gateway API | Supported | Supported | Core, full v1.x | Core (reference implementation) |
| Operational weight | Low (managed AWS data plane) | High (gateway to operate, config store) | Medium | Medium |
| Fit here | Strong for the simple edge this platform needs | Overkill unless API management is required | Good if rich in-cluster L7 routing is needed | Future-facing if standardizing on Gateway API |

Recommendation: AWS Load Balancer Controller as the edge. Grafana/Headlamp go behind an internal ALB with an ACM cert and SSO; OTLP ingest goes behind a private NLB (and a PrivateLink endpoint service for cross-account, see ADR-9). This is the lowest-operational-weight option, it terminates TLS with ACM for free, and it offloads the data plane to AWS. If L7 routing needs grow (many internal hostnames, header-based routing, mTLS between many services), adopt Gateway API via Envoy Gateway rather than reviving an NGINX-based controller. Keep Kong only if the platform later needs genuine API-management features; it is heavier than this use case warrants.

Note on the prior platform: Kong was the standard ingress there. For an observability cluster whose "API" is a handful of internal endpoints, Kong's plugin ecosystem is not exercised, so the simpler AWS-native edge is the better default here.

Consequences: routing config is split between Ingress/Gateway resources and ALB annotations. Pair with ExternalDNS for Route53 records and cert-manager/ACM for TLS (ADR-4).

Sources: [Kubernetes: ingress-nginx retirement](https://kubernetes.io/docs/concepts/services-networking/ingress-controllers/), [Traefik: migrate from ingress-nginx](https://traefik.io/blog/migrate-from-ingress-nginx-to-traefik-now), [Luca Berton: Kong vs Envoy vs Traefik 2026](https://lucaberton.com/blog/kong-vs-envoy-vs-traefik-api-gateway-2026/), [theinfinity.dev: ingress and gateway comparison](https://theinfinity.dev/articles/kubernetes-ingress-gateway-comparison-traefik-istio-kong).

---

### ADR-4 Certificates

Context: TLS is needed at the public-facing edge (internal ALB for Grafana) and potentially internally (service certs, wildcard `*.obs.internal`, mTLS between components).

| Criterion | cert-manager + Let's Encrypt | AWS ACM (on ALB) |
|-----------|------------------------------|-------------------|
| Where it terminates | Anywhere (ALB, in-cluster, pod-mounted) | At the ALB/NLB/CloudFront edge |
| Renewal | Automated by cert-manager | Automated by AWS |
| Operational weight | Higher (operator, IAM for DNS-01) | Near zero |
| Portability | High (certs are K8s Secrets; provider-swappable) | Low (ACM certs are non-exportable, AWS-bound) |
| Wildcards / internal hosts | Yes via DNS-01 | Public ACM only on AWS edge; private CA needs ACM PCA |
| mTLS / pod-mounted certs | Yes | No (public ACM cannot do mTLS at K8s ingress) |

Recommendation: hybrid. Use ACM at the public ALB edge for Grafana/Headlamp, because it auto-renews with zero operational cost and integrates directly with the ALB. Use cert-manager with a Route53 DNS-01 ClusterIssuer for internal certificates (`*.obs.internal`, any service-to-service TLS or mTLS), because those need cluster-managed, portable certs that ACM cannot mount into pods. This matches the platform's portability goal (NFR-9) while keeping the edge simple.

Consequences: two certificate sources to operate. Keep the boundary clean: ACM stops at the ALB, cert-manager owns everything inside the cluster. Pair cert-manager with ExternalDNS using the same Route53 zone.

Sources: [AWS Prescriptive Guidance: cert-manager + Let's Encrypt on EKS](https://docs.aws.amazon.com/prescriptive-guidance/latest/patterns/set-up-end-to-end-encryption-for-applications-on-amazon-eks-using-cert-manager-and-let-s-encrypt.html), [qcecuring: cert-manager vs ACM vs cloud managed certs](https://www.qcecuring.com/blog/cert-manager-vs-acm-vs-cloud-managed-certs), [cert-manager docs: getting started on EKS with Let's Encrypt](https://cert-manager.io/docs/tutorials/getting-started-aws-letsencrypt/).

---

### ADR-5 Node autoscaling

Context: LGTM load is spiky on the read path and steady on the write path. The team has prior Karpenter experience.

| Criterion | Karpenter | Cluster Autoscaler | EKS Auto Mode |
|-----------|-----------|--------------------|----------------|
| Provisioning | Direct EC2 API, pod-driven, ~45-60s | ASG-driven, predefined groups, ~3-4 min | Managed Karpenter inside EKS |
| Instance flexibility | Picks instance types per pending pods | Fixed per node group | Managed, AWS-selected |
| Spot + consolidation | Strong (bin-packing, consolidation) | Basic | Built-in |
| Operational weight | Operate the controller yourself | Operate ASGs | AWS operates it |
| Multi-cloud | AWS-only | Portable across clouds | AWS-only |
| Best for | AWS-native variable workloads | Hybrid/multi-cloud, stable GPU pools | Teams wanting managed autoscaling |

Recommendation: Karpenter, with distinct node pools (system/stateful/elastic per [§7.2](#72-node-pools-karpenter)). It gives sub-minute scale-up for query bursts and Spot bin-packing for the elastic tier. Evaluate EKS Auto Mode, which runs Karpenter as a managed component and removes controller upgrade/operate toil; it is a reasonable default if the team prefers AWS to own the autoscaler. Cluster Autoscaler is not recommended here unless a portable, single autoscaler across non-AWS clusters becomes a requirement.

Consequences: keep stateful components (ingesters, compactors) on On-Demand pools with PodDisruptionBudgets so Spot interruptions and consolidation do not evict unflushed data. Set Karpenter disruption budgets and `do-not-disrupt` annotations on stateful pods.

Sources: [AWS EKS docs: scale compute with Karpenter and Cluster Autoscaler](https://docs.aws.amazon.com/eks/latest/userguide/autoscaling.html), [ScaleOps: Karpenter vs Cluster Autoscaler 2026](https://scaleops.com/blog/karpenter-vs-cluster-autoscaler/), [Tasrie: migrated 50+ clusters](https://tasrieit.com/blog/karpenter-vs-cluster-autoscaler-eks-comparison-2026).

---

### ADR-6 Cluster access

Context: human access to the cluster must be SSO-based and auditable. AWS offers three EKS authentication modes.

| Criterion | aws-auth ConfigMap (CONFIG_MAP) | EKS Access Entries (API) | API_AND_CONFIG_MAP |
|-----------|---------------------------------|---------------------------|---------------------|
| Status | Legacy, being phased out | Recommended for new clusters | Migration bridge |
| Management | Edit a ConfigMap (error-prone, lockout risk) | AWS API, IAM-native | Both, Access Entries win on conflict |
| IAM Identity Center (SSO) | Manual mapping of SSO role ARNs | Maps SSO principals to access policies cleanly | Both |
| Failure mode | Bad edit can lock everyone out | API-managed, no manual YAML | Mixed |
| Granularity | Coarse | Access policies + Kubernetes group mapping | Both |

Recommendation: EKS Access Entries in API mode, mapped to IAM Identity Center permission sets/groups. This removes the aws-auth ConfigMap lockout risk and manages access through the AWS API alongside the rest of IAM. Map two tiers consistent with prior practice: an admins group (full cluster admin) and an engineers group (namespace-scoped, read-mostly with scoped write). Keep `API_AND_CONFIG_MAP` only if a legacy tool still depends on aws-auth during migration.

Both options must be documented because clusters created before access entries, or tools that still write aws-auth, will encounter the ConfigMap. The target is API mode; aws-auth is interop-only.

Consequences: define access via Terraform (`aws_eks_access_entry` + `aws_eks_access_policy_association`) so it is reproducible and reviewable. Standardize a `name.surname` IAM identity convention and required tags (Company, Role) for audit and cost allocation, carried from prior practice. Keep named kubeconfigs per cluster; never point automation at an ambiguous default context.

Sources: [AWS EKS docs: cluster access management](https://docs.aws.amazon.com/eks/latest/best-practices/cluster-access-management.html), [AWS EKS docs: access entries](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html), [oneuptime: aws-auth migration](https://oneuptime.com/blog/post/2026-02-09-eks-access-management-aws-auth/view).

---

### ADR-7 Telemetry collector

Context: agents at the sources and a gateway in the cluster. The default protocol is OTLP; logs migrate off Elasticsearch.

| Criterion | OpenTelemetry Collector | Grafana Alloy | ADOT (AWS Distro for OTel) |
|-----------|--------------------------|----------------|-----------------------------|
| Base | CNCF OTel project | Grafana distribution of OTel Collector | AWS-supported OTel Collector build |
| Config | YAML pipelines | Block-based components (own syntax) | OTel YAML |
| Ecosystem | Largest (contrib components) | Smaller set, Grafana parts polished | OTel subset, AWS-validated |
| LGTM export | Full (OTLP, remote-write, Loki, Tempo) | Native, tightly integrated with LGTM | Full, plus AMP/CloudWatch helpers |
| AWS platform fit | Good | Good | Best (ECS/EC2/EKS recipes, IAM auth) |
| Vendor neutrality | Highest | Grafana-leaning | AWS-leaning |

Recommendation: OpenTelemetry Collector as the standard, in two roles. Run it in gateway mode in the cluster (stateless, autoscaled) to receive OTLP, set the tenant header, and fan out to Mimir/Loki/Tempo. At AWS sources use ADOT, which is the same Collector with AWS-validated ECS/EC2 task definitions and IAM/sigv4 auth, so cross-account export is straightforward. Use Fluent Bit/Fluentd for the Elasticsearch log bridge during migration. Grafana Alloy is an acceptable alternative at the edge where teams want the tightest LGTM integration, but standardizing the gateway on vendor-neutral OTel keeps the wire protocol and pipeline portable (NFR-9).

Consequences: define a small set of golden Collector configs (ECS sidecar, ECS service, EC2 systemd, K8s DaemonSet) and ship them as templates. Enforce consistent resource attributes (`service.name`, `service.namespace`, `deployment.environment`, `trace_id`) at the SDK level so correlation in §6.3 works.

Sources: [Grafana: Alloy as an OTel Collector distribution](https://grafana.com/oss/alloy-opentelemetry-collector/), [AWS Open Source Blog: ADOT cross-account metrics on ECS](https://aws.amazon.com/blogs/opensource/using-aws-distro-for-opentelemetry-collector-for-cross-account-metrics-collection-on-amazon-ecs/), [Grafana docs: collect ECS/Fargate OTel data with Alloy](https://grafana.com/docs/alloy/latest/collect/ecs-opentelemetry-data/).

---

### ADR-8 Infrastructure as Code

Context: the cluster and AWS resources are Terraform-managed; in-cluster workloads are GitOps-managed. The prior direction was to consolidate on EKS + Helm + ArgoCD + Terraform and drop CloudFormation/SAM/Serverless wrappers.

| Choice | Recommendation | Rationale |
|--------|----------------|-----------|
| Cluster module | Hand-rolled native resources in this draft; `terraform-aws-modules/eks` is the alternative | The draft (`terraform/modules/eks`) builds the control plane, IAM/OIDC, core add-ons, bootstrap node group, and Karpenter plumbing from native `aws_*` resources for full control and to carry the prior platform's exact patterns. The community module is well maintained and removes boilerplate; adopt it if the maintenance cost of the hand-rolled module outgrows the control it buys. |
| State | S3 backend with native S3 locking (`use_lockfile`, Terraform >= 1.11), one key per environment | Removes local-state race and lockout problems; no DynamoDB lock table to provision |
| Layering | Terraform for AWS (VPC, EKS, S3, IAM, Route53, ALB controller IRSA); ArgoCD/Helm for in-cluster | Clean seam: AWS in Terraform, workloads in Git |
| Terragrunt | Add only when multi-environment duplication becomes painful | Start plain; introduce DRY orchestration when the pain is real |
| No CF/SAM wrappers | Use native Terraform resources, not `aws_cloudformation_stack` | Avoids opaque nested-stack drift seen previously |

Recommendation: start with plain Terraform and an S3 remote backend with native state locking (`use_lockfile`, Terraform >= 1.11 — no DynamoDB lock table), one state key per environment. The draft hand-rolls the EKS cluster and AWS-side resources as native `aws_*` resources (see `terraform/modules/eks`) to keep full control over the control plane, IAM, add-ons, and Karpenter wiring and to carry over the prior platform's proven patterns; `terraform-aws-modules/eks` is a valid alternative to cut boilerplate once the hand-rolled module's maintenance cost outweighs the control. Keep the boundary strict: Terraform provisions the cluster and AWS-side resources (including IRSA roles for LGTM and add-ons), and ArgoCD/Helm own everything running inside the cluster. Adopt Terragrunt when the number of environments makes copy-pasted backend/provider blocks a maintenance cost, not before.

Consequences: bootstrap order matters: Terraform creates the cluster and ArgoCD; ArgoCD then reconciles the rest. Document the bootstrap so the platform is reproducible from zero. Avoid having Terraform and ArgoCD both manage the same Kubernetes object.

Sources: [terraform-aws-modules/terraform-aws-eks](https://github.com/terraform-aws-modules/terraform-aws-eks), [DEV: production-ready Terraform remote state](https://dev.to/aws-builders/a-better-way-to-write-production-ready-terraform-part-2-remote-state-management-1j5d), [oneuptime: Terragrunt vs Terraform](https://oneuptime.com/blog/post/2026-02-23-how-to-understand-terragrunt-vs-terraform/view).

---

### ADR-9 Private network access

Context: two distinct access needs. (1) Cross-account telemetry ingest from monitored accounts and on-prem, with no public endpoints. (2) Operator and engineer access to the cluster and internal UIs.

#### Cross-account ingest

| Option | Fit | Notes |
|--------|-----|-------|
| AWS PrivateLink (endpoint service on NLB) | Recommended | Account-to-account without VPC peering; private DNS; no internet; granular per-consumer allow |
| VPC peering | Possible | Simple for a few accounts; CIDR overlap and mesh growth become a problem at scale |
| Transit Gateway | For broad connectivity | Good if many accounts already share a TGW; more setup than PrivateLink for a single service |
| Public endpoint + auth | Rejected | Violates the no-public-ingest requirement |

Recommendation: expose the OTLP ingest NLB as a PrivateLink endpoint service. Each monitored account creates an interface endpoint to it. This keeps ingest off the internet, avoids CIDR-overlap issues, and lets the platform allow or revoke consumers per account. ECS Anywhere and on-prem hosts reach the same NLB over the existing Direct Connect/VPN into a connected VPC. Authenticate writes with IAM (sigv4 via ADOT) and set the tenant header at the gateway.

#### Operator and human access

| Option | Fit | Notes |
|--------|-----|-------|
| Tailscale (WireGuard mesh) | Recommended for fast engineer access | Easiest setup; L3/L4 reachability to private services and the API server; identity-based ACLs |
| AWS Client VPN | AWS-native alternative | No third party; heavier to manage; good if Tailscale is not allowed |
| Pomerium / Teleport / StrongDM | For L7 SSO-gated app access | Stronger for per-app authz and audit; more to operate |
| Private ALB + SSO | Used for Grafana/Headlamp | Web UIs sit behind an internal ALB gated by SSO regardless of the VPN choice |
| Bastion + port-forward | Break-glass only | Keep as a fallback, not the daily path |

Recommendation: serve Grafana and Headlamp behind an internal ALB gated by SSO (works for anyone already on the corporate network/VPN). For kubectl and direct private-service access, use Tailscale with identity-based ACLs as the fast default, or AWS Client VPN if a third-party mesh is not permitted. Reserve a bastion plus `kubectl port-forward` as documented break-glass only. Consider Pomerium/Teleport later if per-application SSO and session audit become requirements beyond what the ALB+SSO edge provides.

Consequences: the API server stays private (or restricted public with allow-lists). Document both the PrivateLink consumer setup for source accounts and the operator VPN onboarding.

Sources: [AWS Open Source Blog: cross-account metrics with ADOT](https://aws.amazon.com/blogs/opensource/using-aws-distro-for-opentelemetry-collector-for-cross-account-metrics-collection-on-amazon-ecs/), [DNX: AWS OpenTelemetry centralised observability multi-account](https://dnx.solutions/aws-opentelemetry-for-centralised-observability-in-a-multi-account-architecure/), [Tailscale: managing access to Kubernetes](https://tailscale.com/learn/managing-access-to-kubernetes-with-tailscale), [Pomerium: Tailscale alternatives](https://www.pomerium.com/blog/tailscale-alternatives).

---

### ADR-10 In-cluster AWS authentication (Pod Identity vs IRSA)

Context: every in-cluster component that talks to AWS needs credentials — the LGTM backends to their S3 buckets, the EBS CSI driver, the Karpenter controller, ExternalDNS/cert-manager to Route53, the AWS Load Balancer Controller. The platform mandates no static keys ([§8.2](#82-security)). AWS offers two keyless mechanisms: IAM Roles for Service Accounts (IRSA, 2019) and EKS Pod Identity (GA Nov 2023). The current draft (`terraform/modules/eks/iam.tf`, `terraform/modules/observability-storage/irsa.tf`) uses IRSA.

| Criterion | IRSA | EKS Pod Identity |
|-----------|------|-------------------|
| Trust mechanism | OIDC provider per cluster; the cluster's issuer URL is baked into every role's trust policy | `aws_eks_pod_identity_association` maps role ↔ namespace/serviceaccount; no OIDC trust in the role |
| Cluster prerequisite | One IAM OIDC provider per cluster | Pod Identity Agent EKS add-on (a DaemonSet) |
| Cross-cluster reuse | A role is tied to one cluster's OIDC URL; N clusters = N trust statements | One role, reused via an association per cluster; add a cluster with one association, no IAM edit |
| Setup per workload | Author a trust policy with `sub`/`aud` string conditions | One association resource; no trust-policy string-building |
| Fargate | Supported | Not supported on Fargate (use IRSA there) |
| Maturity / ecosystem | Battle-tested; every Helm chart supports the SA annotation | Newer; broad but not universal chart support; AWS-recommended default for new clusters in 2026 |

Recommendation: adopt EKS Pod Identity as the default for new in-cluster workloads, and keep IRSA where it is still required. Pod Identity removes the per-cluster OIDC trust-policy juggling that makes the production clone of this platform tedious (every role re-encoding the issuer URL), and it is AWS's recommended path for new clusters. Enable the EKS Pod Identity Agent add-on, then create a Pod Identity association per component (Mimir/Loki/Tempo → their buckets, EBS CSI, Karpenter, LB controller, ExternalDNS, cert-manager). Retain IRSA for: any Fargate-scheduled pod (Pod Identity is EC2-only), and any chart/controller version that does not yet support Pod Identity. There is no IRSA deprecation, so a mixed model is fully supported and low-risk.

Consequences: the `eks` and `observability-storage` modules gain `aws_eks_pod_identity_association` resources and the Pod Identity Agent add-on; the OIDC provider and IRSA roles stay for the exceptions above. Document per component which mechanism it uses so the production clone is reproducible. The S3 access policies (least-privilege, one component per bucket) are unchanged — only the trust mechanism differs.

Sources: [AWS Containers Blog: EKS Pod Identity](https://aws.amazon.com/blogs/containers/amazon-eks-pod-identity-a-new-way-for-applications-on-eks-to-obtain-iam-credentials/), [AWS EKS docs: Pod Identities](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html), [AWS EKS docs: IAM roles for service accounts](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html), [AWS Builder Center: IRSA vs Pod Identity](https://builder.aws.com/content/3B76CLg0IEmLTN9gdnThnVmykm5/irsa-vs-pod-identity-rethinking-workload-identity-in-amazon-eks).

---

### ADR-11 Karpenter operating model (self-managed vs EKS Auto Mode)

Context: ADR-5 chose Karpenter for node autoscaling. There are two ways to run it. Self-managed: the team installs the Karpenter controller (via ArgoCD here) and provisions its IAM role, interruption SQS queue, EventBridge rules, and node instance profile — which is exactly what `terraform/modules/eks/karpenter.tf` does today. EKS Auto Mode (GA Dec 2024): AWS runs a managed Karpenter, manages node IAM and the data plane on Bottlerocket, and bills a per-instance management fee (~12% on top of EC2 On-Demand).

| Criterion | Self-managed Karpenter | EKS Auto Mode |
|-----------|------------------------|----------------|
| Who operates the controller | You (upgrades, IAM, SQS/EventBridge plumbing) | AWS |
| Terraform surface | Controller IRSA/Pod Identity, interruption queue, EventBridge rules, node instance profile, bootstrap node group | Mostly removed; AWS owns node IAM and the data plane |
| Node OS / access | Any AMI; SSH/SSM available | Bottlerocket only; no node SSH/SSM access |
| Version control | Pin and choose Karpenter versions and NodePool config | AWS-managed version and defaults |
| Cost | EC2 only | EC2 + ~12% management fee |
| Best for | Full control, custom AMIs, large fleets, specific Karpenter versions | Teams wanting autoscaling to "just work" with minimal ops |

Recommendation: keep self-managed Karpenter for the POC and initial production, because it gives full control over NodePools (the system/stateful/elastic split in [§7.2](#72-node-pools-karpenter), `do-not-disrupt` on stateful pods) and avoids the per-instance fee on a cluster that will run sizeable stateful fleets. The plumbing already exists in `karpenter.tf` and is a known pattern from the prior platform. Re-evaluate EKS Auto Mode once the platform is steady-state: if controller upgrades and the interruption plumbing become recurring toil and the workloads tolerate Bottlerocket-only nodes with no SSH/SSM, Auto Mode trades the ~12% fee for AWS owning that operational surface. Adopting Auto Mode would let us delete most of `karpenter.tf` and the bootstrap node group.

Consequences: the draft commits to the self-managed path (interruption SQS + EventBridge + controller role + node instance profile, controller and NodePools via ArgoCD). Keep the controller IAM scoped to Karpenter's published v1 policy and stateful pools On-Demand with PodDisruptionBudgets. If Auto Mode is later adopted, plan a migration that drains self-managed NodePools and removes the AWS-side plumbing in one change.

Sources: [AWS News Blog: EKS Auto Mode](https://aws.amazon.com/blogs/aws/streamline-kubernetes-cluster-management-with-new-amazon-eks-auto-mode/), [AWS EKS best practices: Auto Mode](https://docs.aws.amazon.com/eks/latest/best-practices/automode.html), [AWS re:Post: EKS Auto Mode vs Karpenter](https://repost.aws/articles/ARpmjGWmwWQuiGg3_NOnfLDg/eks-automode-vs-karpenter), [Karpenter docs](https://karpenter.sh/).

---

### ADR-12 Terraform delivery (Atlantis)

Context: ADR-8 fixed the IaC layering (Terraform for AWS, GitOps for in-cluster) and the state backend. What is still open is *how* Terraform runs. "No click-ops for platform state" (PRD §9) has to include terraform itself: applies from engineer laptops mean unreviewed plans, racing writers on the same state, and credentials spread across workstations. The in-cluster workloads already get this discipline from ArgoCD; the AWS side needs its equivalent.

| Criterion | Atlantis | Plain CI (GitHub Actions) | HCP Terraform (TFC) | Spacelift / env0 |
|-----------|----------|---------------------------|----------------------|-------------------|
| Model | Self-hosted PR automation: plan on PR, apply on `atlantis apply` comment | Pipeline runs plan/apply on events you script | SaaS runners, policy, state hosting | SaaS orchestration, policies, drift detection |
| Review fit | Plan output posted on the PR; apply gated on approval + mergeable | Plan buried in job logs; apply gating hand-rolled | Good UI, plan on PR | Good UI, plan on PR |
| Locking | Locks a project per PR, on top of the S3 state lock | None beyond the backend lock; concurrent PRs race | Managed | Managed |
| Credentials | One server, one IAM role (assume per-env roles); nothing on laptops | Per-pipeline OIDC role (also fine) | State and runs leave the account | Runs leave the account |
| Cost / weight | One small container to operate; free | Free; more YAML to maintain over time | Per-user pricing grows with the team | Paid |
| Fit here | Purpose-built for this repo shape (few envs, S3 backend, PR flow) | Acceptable fallback | Conflicts with keeping state/creds in-account | More than this platform needs |

Recommendation: Atlantis. It mirrors the ArgoCD model on the AWS side — Git is the interface, the diff (plan) is reviewed where the code is reviewed, and apply is an explicit, gated action (`atlantis apply` after approval). The repo-level `atlantis.yaml` defines one project per environment with `-var-file` wired in, autoplans both environments when a shared module changes, and requires approved + mergeable + undiverged before any apply. Credentials collapse to one server-side role that assumes per-environment roles; engineers stop needing local apply rights at all (plan-only rights remain useful for development).

Where it runs — the chicken-and-egg: Atlantis must not run on a cluster it provisions, or a bad apply can take down the thing that fixes it. Run the server outside the blast radius: a small ECS Fargate service (or single EC2 instance) in a management/tooling account, reachable only from the Git provider's webhooks and the corporate network. The very first apply per environment (state bucket + this stack) is manual from an admin session; everything after goes through PRs.

Consequences: the webhook endpoint must be locked down (webhook secret, allow-list) because Atlantis executes code on PR events; pin the Terraform version in the server image to match `required_version` (>= 1.11); Atlantis locks a project while a PR is open, which serializes changes per environment — that is a feature, not a bug, for production. Drift outside PRs stays invisible (no continuous plan), so schedule a periodic plan or rely on the monthly review until drift detection is worth adding.

Sources: [Atlantis docs](https://www.runatlantis.io/docs/), [Atlantis repo-level config](https://www.runatlantis.io/docs/repo-level-atlantis-yaml.html), [Atlantis security](https://www.runatlantis.io/docs/security.html).

## 10. Quality Requirements

### Quality tree

```mermaid
flowchart LR
  Q["Platform quality"]
  Q --> AV["Availability"]
  Q --> ISO["Tenant isolation"]
  Q --> OPS["Operability"]
  Q --> PERF["Performance"]
  Q --> COST["Cost efficiency"]
  Q --> SEC["Security"]
  AV --> AV1["Query path survives single-AZ loss"]
  ISO --> ISO1["Tenant A cannot read tenant B"]
  OPS --> OPS1["Reproducible from Git + terraform"]
  PERF --> PERF1["Query latency targets per signal"]
  COST --> COST1["Per-tenant cost visibility"]
  SEC --> SEC1["No static keys, private ingest, SSO"]
```

### Quality scenarios

| ID | Scenario | Target |
|----|----------|--------|
| QS-1 | An AZ goes down | Ingest and query continue; replication factor 3 on ingesters across 3 AZs; no data loss for already-acknowledged writes |
| QS-2 | Tenant A queries with tenant B's data range | Server rejects; no cross-tenant data returned |
| QS-3 | Rebuild the platform from scratch | `terraform apply` + ArgoCD reconcile recreates the cluster and workloads; only S3 data and secrets are external state |
| QS-4 | Dashboard query over 24h of one service's metrics | Returns within an agreed latency budget (set during POC, for example p95 < 5s) |
| QS-5 | A team's metrics spike in cardinality | Per-tenant limits cap ingest; the tenant is throttled, other tenants unaffected; alert fires to platform team |
| QS-6 | Operator runs a command against the wrong cluster | Named kubeconfig + explicit context prevent it; automation fails fast on cluster mismatch |
| QS-7 | Spot reclamation hits an elastic node | Queriers/gateway reschedule; ingesters unaffected (On-Demand pool) |

### Sizing approach

Size from measured POC numbers, not guesses. The three drivers are active series (Mimir), log GB/day (Loki), and spans/sec (Tempo). Capture them per tenant in the POC, then size ingesters and queriers from the Grafana Helm chart production guidance and set per-tenant limits with headroom. Re-evaluate at each onboarding wave.

## 11. Risks and Technical Debt

### Risk register

| Risk | Impact | Mitigation |
|------|--------|------------|
| High-cardinality metrics | Mimir cost and query latency blow up | Per-tenant series limits; cardinality dashboards; relabeling at the gateway; educate teams on label hygiene |
| GitOps mis-targeting a cluster | Whole app tree lands in the wrong cluster | Explicit ArgoCD destinations; forbid manual `kubectl apply` of Applications; one ArgoCD per cluster in POC |
| Stale-sync masking failed rollouts | ArgoCD reports Synced while running old config | Force `revision: HEAD` and hard refresh in sync automation; validate the running version after sync |
| Stateful config drift (Grafana first-init secret) | Secret rotation has no effect after DB init | External Postgres for Grafana; provision dashboards/datasources from Git; manage admin via SSO |
| Cross-account network complexity | Ingest path fragile or over-permissive | Standardize on PrivateLink; document consumer setup; per-consumer allow-lists |
| ingress-nginx retirement | Unsupported, unpatched controller | Use AWS LB Controller; avoid ingress-nginx for new platforms (ADR-3) |
| Spot interruption of ingesters | Recent unflushed data at risk | Keep ingesters on On-Demand; PDBs; graceful shutdown to flush to S3 |
| Lens licensing/retirement | Tooling gap for teams | Standardize on Headlamp + k9s (ADR-2) |
| Tenant onboarding toil | Manual, error-prone team setup | Template tenant config (limits, retention, Grafana org, datasources) in Git; one PR per tenant |

### Lessons carried from the prior multi-cluster EKS platform

These are concrete operating lessons, mapped to where they shape this design:

- ArgoCD in-cluster destinations are a footgun. When `destination.server` is `https://kubernetes.default.svc`, the target cluster is decided by which ArgoCD applied the manifest, not by Git. A manual apply to the wrong instance rendered an entire tree into the wrong cluster. Design response: explicit destinations, no manual Application applies, one ArgoCD per cluster in the POC (ADR-1, §8.4).
- Trusting ArgoCD's cached sync status hid failed rollouts; apps reported Synced while running an old image because the sync call lacked `revision: HEAD` and a refresh. Design response: force HEAD and hard refresh, then verify the running version (risk register, QS-3).
- Grafana reads its admin secret only on first init; an existing PVC/DB ignores later secret changes. Design response: external Postgres, declarative provisioning, SSO for admin (§8.5).
- Operating against the wrong cluster is easy with a shared default kubeconfig. Design response: named kubeconfigs per cluster and fail-fast cluster checks in automation (ADR-6, QS-6).
- The IaC direction that worked was consolidating on EKS + Helm + ArgoCD + Terraform and dropping CloudFormation/SAM wrappers. Design response: that is the baseline here (ADR-8).
- A hub-and-spoke observability topology (regional central cluster, spokes shipping over a private hosted zone) was the working pattern. Design response: central observability account/cluster with private ingest, extensible to a per-region hub if scale requires it (§3, §7).
- IAM hygiene mattered for audit and cost: `name.surname` identities, required Company/Role tags, and admin/engineer tiers. Design response: same conventions for cluster access (ADR-6).

### Technical debt to track from day one

- POC may start in single-binary/`lgtm-distributed` mode; record the migration to fully distributed charts as planned work, not a surprise.
- The Elasticsearch log bridge is transitional; set a per-team decommission date so Fluentd-from-ES does not become permanent.
- Profiling and synthetic monitoring are deferred; note the integration points (Pyroscope datasource, k6) so they are not bolted on awkwardly later.

## 12. Glossary

| Term | Meaning |
|------|---------|
| LGTM | Loki, Grafana, Tempo, Mimir |
| Mimir | Horizontally scalable, Prometheus-compatible long-term metrics store on object storage |
| Loki | Log aggregation system indexed by labels, backed by object storage |
| Tempo | Distributed tracing backend on object storage; metrics-generator emits span metrics |
| OTLP | OpenTelemetry Protocol, the default wire format for metrics/logs/traces |
| OTel Collector | Vendor-neutral agent/gateway that receives, processes, and exports telemetry |
| ADOT | AWS Distro for OpenTelemetry, an AWS-supported Collector build |
| Alloy | Grafana's OTel Collector distribution with block-based config |
| IRSA | IAM Roles for Service Accounts, pod-level AWS access without static keys |
| EKS Pod Identity | Newer alternative to IRSA for pod-level AWS access |
| Access Entries | EKS API-based cluster access management, replacing the aws-auth ConfigMap |
| IAM Identity Center | AWS SSO service for centralized human identity and access |
| Tenant | An isolated data scope identified by `X-Scope-OrgID`; one per team here |
| PrivateLink | AWS service for private, account-to-account connectivity via endpoint services |
| Karpenter | Pod-driven EC2 node autoscaler for EKS |
| app-of-apps | ArgoCD pattern where one root Application manages child Applications |
| Headlamp | Web-based, extensible Kubernetes UI (CNCF Sandbox) |
| k9s | Terminal UI for Kubernetes |

## 13. References

External sources consulted (June 2026):

- GitOps: [DEV ArgoCD vs FluxCD](https://dev.to/mechcloud_academy/the-gitops-standard-in-2026-a-comparative-research-analysis-of-argocd-and-fluxcd-46d8), [Northflank](https://northflank.com/blog/flux-vs-argo-cd), [Tasrie](https://tasrieit.com/blog/argocd-vs-flux-gitops-comparison-2026)
- Operator UI: [Bytebase](https://www.bytebase.com/blog/top-open-source-kubernetes-dashboard/), [k8studio](https://k8studio.io/blogs/openlens-alternatives-2026/), [SRExpert](https://srexpert.cloud/blog/best-lens-alternatives-kubernetes-2026)
- Ingress: [Kubernetes ingress controllers](https://kubernetes.io/docs/concepts/services-networking/ingress-controllers/), [Traefik migration](https://traefik.io/blog/migrate-from-ingress-nginx-to-traefik-now), [Luca Berton gateway benchmark](https://lucaberton.com/blog/kong-vs-envoy-vs-traefik-api-gateway-2026/), [theinfinity.dev](https://theinfinity.dev/articles/kubernetes-ingress-gateway-comparison-traefik-istio-kong)
- Certificates: [AWS Prescriptive Guidance](https://docs.aws.amazon.com/prescriptive-guidance/latest/patterns/set-up-end-to-end-encryption-for-applications-on-amazon-eks-using-cert-manager-and-let-s-encrypt.html), [qcecuring](https://www.qcecuring.com/blog/cert-manager-vs-acm-vs-cloud-managed-certs), [cert-manager docs](https://cert-manager.io/docs/tutorials/getting-started-aws-letsencrypt/)
- Autoscaling: [AWS EKS autoscaling](https://docs.aws.amazon.com/eks/latest/userguide/autoscaling.html), [ScaleOps](https://scaleops.com/blog/karpenter-vs-cluster-autoscaler/), [Tasrie](https://tasrieit.com/blog/karpenter-vs-cluster-autoscaler-eks-comparison-2026)
- Cluster access: [AWS cluster access management](https://docs.aws.amazon.com/eks/latest/best-practices/cluster-access-management.html), [AWS access entries](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html), [oneuptime](https://oneuptime.com/blog/post/2026-02-09-eks-access-management-aws-auth/view)
- Collector: [Grafana Alloy](https://grafana.com/oss/alloy-opentelemetry-collector/), [AWS ADOT cross-account](https://aws.amazon.com/blogs/opensource/using-aws-distro-for-opentelemetry-collector-for-cross-account-metrics-collection-on-amazon-ecs/), [Grafana Alloy ECS](https://grafana.com/docs/alloy/latest/collect/ecs-opentelemetry-data/)
- LGTM on EKS: [Grafana Mimir production Helm](https://grafana.com/docs/helm-charts/mimir-distributed/latest/run-production-environment-with-helm/), [Loki Helm on AWS](https://grafana.com/docs/loki/latest/setup/install/helm/deployment-guides/aws/)
- IaC: [terraform-aws-eks](https://github.com/terraform-aws-modules/terraform-aws-eks), [DEV remote state](https://dev.to/aws-builders/a-better-way-to-write-production-ready-terraform-part-2-remote-state-management-1j5d), [oneuptime Terragrunt vs Terraform](https://oneuptime.com/blog/post/2026-02-23-how-to-understand-terragrunt-vs-terraform/view)
- Private access: [DNX multi-account observability](https://dnx.solutions/aws-opentelemetry-for-centralised-observability-in-a-multi-account-architecure/), [Tailscale Kubernetes](https://tailscale.com/learn/managing-access-to-kubernetes-with-tailscale), [Pomerium alternatives](https://www.pomerium.com/blog/tailscale-alternatives)
