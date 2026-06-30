# FinOps Layer - Cost Model, Allocation, and Controls

> Cross-cutting cost-management layer for the observability platform defined in [PRD.md](./PRD.md) and [ARCHITECTURE.md](./ARCHITECTURE.md), reflecting the tenant-equals-service model and single-purpose cluster from [SCENARIO-NOTES.md](./SCENARIO-NOTES.md). FinOps is a layer, not a component: it spans collection, storage, query, compute, and network, and it sets the controls that keep the platform affordable as it scales.

| Field | Value |
|-------|-------|
| Status | Draft for review |
| Version | 0.1 |
| Date | 2026-06-25 |
| Owner | Platform Engineering + FinOps |
| Affects | PRD §3, §6, §10; ARCHITECTURE §8 (new §8.8), §10, §11 |

---

## 1. Why observability needs its own FinOps layer

An observability platform can cost more than parts of the estate it monitors. Cost scales with telemetry volume, not with business value, and three behaviors drive runaway spend: high-cardinality metrics, verbose logs, and unsampled traces. Without controls, a single mis-instrumented service can multiply platform cost while adding no signal.

The platform is also single-purpose: every dollar it spends is observability overhead on the wider estate. The governing ratio is observability cost as a percentage of the monitored estate's infrastructure cost. Keep that ratio explicit and bounded.

This layer makes cost visible per service, attributes it to the team that owns the service, and enforces controls so that visibility turns into action.

## 2. Cost drivers, ranked

```mermaid
flowchart TB
  subgraph drivers["What you actually pay for"]
    C["Compute (EC2 via Karpenter): ingesters, queriers, compactors, gateway"]
    S["S3: storage GB + request volume (Loki is request-heavy)"]
    N["Network: cross-AZ replication, cross-account/region egress, NAT, PrivateLink"]
    D["Managed deps: RDS/Aurora for Grafana, KMS, Secrets Manager, ALB/NLB hours"]
  end
  T["Telemetry volume = active series + log GB/day + spans/sec"] --> C
  T --> S
  T --> N
```

| Rank | Driver | Scales with | Primary lever |
|------|--------|-------------|---------------|
| 1 | Compute (ingest + query) | active series, ingest rate, query concurrency | right-sizing, Spot for stateless, Mimir Adaptive Metrics |
| 2 | S3 storage | retained GB across metrics/logs/traces | retention tiers, lifecycle to IA/Glacier, compression |
| 3 | S3 requests | Loki chunk/index GET/PUT volume | caching (memcached) to cut GETs, chunk sizing |
| 4 | Cross-AZ data transfer | RF=3 ingester replication, query fan-out | zone-aware replication, keep reads in-zone |
| 5 | Cross-account / cross-region egress | telemetry shipped from monitored accounts | PrivateLink (per-GB + per-hour), regional collection, compression at source |
| 6 | Managed dependencies | fixed + usage | right-size Aurora, consolidate NLB/ALB, KMS request batching |

The hidden one is rank 4. Replication factor 3 means every ingested sample crosses availability zones twice, and inter-AZ transfer is billed both directions. Zone-aware routing on the read path and tuned replication are real money, not micro-optimization.

## 3. Unit economics

Track cost per unit of telemetry so capacity and pricing conversations use the same numbers. Derive each from the AWS Cost and Usage Report (CUR) divided by the per-tenant usage metrics the LGTM components already expose.

| Unit metric | Definition | Use |
|-------------|------------|-----|
| $ / active series / month | Mimir compute + storage attributable to metrics, over active series | metrics budgeting and cardinality pricing |
| $ / GB ingested logs | Loki cost over ingested log volume | log budgeting; flags verbose services |
| $ / million spans | Tempo cost over spans stored after sampling | trace budgeting; tunes sampling rate |
| $ / monitored service | total attributable cost per service tenant | showback, onboarding estimates |
| Observability cost ratio | platform cost / monitored estate infra cost | the headline guardrail (set a target, for example keep under 5-10%) |

These are placeholders until the POC produces real numbers. Capture them in the POC (PRD §8) and recompute monthly.

## 4. Cost allocation: tenant equals service

Because the storage tenant is the monitored service (SCENARIO-NOTES §2), per-tenant usage maps directly to per-service cost. Allocation is therefore mechanical, not estimated.

```mermaid
flowchart LR
  cur["AWS CUR (compute, S3, network, deps)"] --> alloc["Allocation engine"]
  usage["Per-tenant usage from Mimir/Loki/Tempo (series, GB, spans)"] --> alloc
  alloc -->|"split by usage share"| svc["Cost per service tenant"]
  svc -->|"map service to owner"| team["Showback per team"]
  shared["Shared platform overhead (Grafana, management add-ons, control plane)"] --> tax["Platform tax line"]
  tax --> team
```

Rules:

- Direct costs (ingest, storage, query attributable to a tenant) split by that tenant's usage share of each driver.
- Shared overhead (Grafana, ArgoCD, Karpenter, cert-manager, the EKS control plane, self-monitoring) is a platform tax, allocated either flat per service or pro-rata by total usage. State which; default to pro-rata by usage so heavy users carry more of the shared load.
- Service-to-owner mapping reuses the same Git-managed tenant registry that drives tenant onboarding (SCENARIO-NOTES §2). One source of truth for both isolation and cost.
- Start with showback (visibility, no billing). Move to chargeback only once the numbers are trusted and stable.

## 5. Guardrails: limits as cost controls

The per-tenant limits already specified for isolation double as cost ceilings. Treat them as the primary cost control, enforced server-side so a misbehaving service cannot exceed its budget.

| Control | Mechanism | Cost effect |
|---------|-----------|-------------|
| Ingestion rate / burst caps | Mimir/Loki/Tempo per-tenant limits | hard ceiling on ingest-driven compute and storage |
| Max active series / streams | per-tenant limits | bounds the rank-1 cost driver (cardinality) |
| Max spans / trace sampling | tail-based sampling at the collector | bounds Tempo ingest before it reaches storage |
| Retention per signal per tenant | lifecycle + compactor settings | bounds the rank-2 driver |
| Budgets and anomaly alerts | AWS Budgets + Grafana alert on usage deltas | catches a cost spike in hours, not at month-end |
| Onboarding cost estimate | required field in the tenant PR | no service is added without an expected cost |

A blocked tenant that hits its limit is the system working as designed: it protects every other tenant's cost and the platform's stability. Surface the throttle to the owning team with the cost context so they fix instrumentation rather than just request a higher limit.

## 6. Optimization levers

### Per signal

| Signal | Lever | Notes |
|--------|-------|-------|
| Metrics (Mimir) | Adaptive Metrics | aggregates away unused label combinations; one of the largest savings on metrics |
| Metrics | cardinality review per tenant | drop or relabel high-cardinality labels at the gateway before ingest |
| Metrics | span-metrics cardinality | Tempo metrics-generator can create large series counts; bound its label set |
| Logs (Loki) | structured metadata + retention | keep high-value fields indexed, expire aggressively per tenant |
| Logs | caching (memcached/results cache) | cuts the rank-3 S3 request bill and speeds queries |
| Logs | drop/sample at the collector | filter debug noise before it leaves the source |
| Traces (Tempo) | tail-based sampling | sample at the collector; keep errors and slow traces, drop the rest |
| Traces | metrics-generator scope | generate span metrics only where the RED view is used |

### Infrastructure

| Area | Lever | Notes |
|------|-------|-------|
| Compute | Spot for stateless tier | queriers, gateway, distributors on Spot with On-Demand fallback (ARCHITECTURE §7.2) |
| Compute | right-size requests + VPA recommendations | over-requested CPU/memory wastes Karpenter capacity |
| Compute | Karpenter consolidation | bin-pack and consolidate underused nodes |
| Storage | S3 lifecycle tiering | Standard to IA per signal, Intelligent-Tiering for unpredictable access, expire incomplete multipart uploads |
| Network | zone-aware replication and reads | keep query reads in-zone to cut cross-AZ transfer |
| Network | compress at source | OTLP gzip and batching reduce egress and PrivateLink GB |
| Network | regional collection | aggregate per region before shipping to the central cluster to avoid per-source long-haul egress |
| Deps | right-size Aurora for Grafana | Grafana metadata is small; do not over-provision |

## 7. Tooling and dashboards

| Need | Tool | Source |
|------|------|--------|
| Kubernetes-level cost (per namespace/workload/node) | OpenCost | listed as optional add-on in SCENARIO-NOTES §3 |
| AWS-level cost (S3, transfer, EC2, deps) | AWS CUR via Athena + Cost Explorer | account billing data |
| Per-tenant telemetry usage | Mimir/Loki/Tempo per-tenant usage metrics | scraped into Mimir |
| Unified FinOps view | Grafana dashboards joining CUR + usage | the same Grafana the platform already runs |
| Budgets and anomaly detection | AWS Budgets + AWS Cost Anomaly Detection + Grafana alerts | billing + usage |

The FinOps dashboards live in the platform's own Grafana: cost by service tenant, unit economics over time, top cardinality contributors, S3 request and storage trend, cross-AZ transfer, and the observability cost ratio. Provision them from Git like every other dashboard.

## 8. FinOps operating model

Follow the FinOps Foundation phases. Each phase has a clear output and owner.

```mermaid
flowchart LR
  inform["Inform: visibility, allocation, unit economics"] --> optimize["Optimize: rightsizing, sampling, lifecycle, cardinality"]
  optimize --> operate["Operate: budgets, anomaly alerts, reviews, policy"]
  operate --> inform
```

| Phase | Output | Cadence |
|-------|--------|---------|
| Inform | per-service showback, unit-economics dashboard, cost ratio | continuous; reviewed monthly |
| Optimize | rightsizing, sampling, adaptive metrics, lifecycle, cardinality fixes | continuous; tracked as backlog items |
| Operate | budgets, anomaly alerts, monthly cost review, onboarding estimates, decommission policy | monthly review, alerts in real time |

Responsibilities:

- Platform engineering owns infrastructure levers (compute, storage, network, caching, sampling defaults).
- Service-owning teams own their tenant's cost: cardinality hygiene, log verbosity, sampling appropriateness. Showback makes this their number.
- FinOps/finance owns the budget envelope, the cost ratio target, and the monthly review.

A monthly cost review walks the top cost movers, the worst unit-economics offenders, and any tenant near its limits, and turns each into either an optimization item or a limit/budget decision.

## 9. KPIs and targets

| KPI | Target (set in POC, tune in production) |
|-----|------------------------------------------|
| Observability cost ratio | under an agreed ceiling of estate infra cost (for example 5-10%) |
| $ / active series / month | trending flat or down as volume grows |
| Spot coverage of stateless tier | high majority of stateless compute on Spot |
| Cost allocated to a named service tenant | near 100% (minimal unallocated) |
| Time to detect a cost anomaly | hours, via budgets and anomaly alerts, not month-end |
| Tenants onboarded with a cost estimate | 100% |

## 10. FinOps-specific risks

| Risk | Impact | Mitigation |
|------|--------|------------|
| Cardinality explosion in one tenant | metrics compute and storage spike | per-tenant series limits, gateway relabeling, Adaptive Metrics, cardinality dashboard |
| Unsampled traces | Tempo ingest and storage blow up | tail-based sampling default at the collector |
| Loki S3 request bill | request cost exceeds storage cost | caching tier, chunk sizing, query limits |
| Cross-AZ transfer underestimated | silent recurring cost from RF=3 | zone-aware reads, monitor inter-AZ transfer as a first-class metric |
| Unallocated shared cost grows | platform tax balloons, showback loses credibility | keep the management footprint lean (single-purpose cluster helps), review the tax line monthly |
| Budgets without enforcement | alerts ignored, spend drifts | tie limits to budgets so the ceiling is technical, not just a notification |
| Self-monitoring cost | watching the watcher adds spend | keep the independent heartbeat path minimal (SCENARIO-NOTES §3) |

## 11. Fold-in pointers

To integrate this layer into the main documents at the next revision:

- ARCHITECTURE: add §8.8 "FinOps and cost controls" summarizing §2, §4, §5 here, and link out to this file as the detailed layer.
- ARCHITECTURE §10: add cost quality scenarios (cost anomaly detected within hours; a tenant exceeding its limit is throttled without affecting others; observability cost ratio stays under target).
- ARCHITECTURE §11: cross-reference the FinOps-specific risks in §10 here so the risk register is complete.
- PRD §3: keep FinOps as a first-class stakeholder; add the cost ratio as a product success metric.
- PRD §6 (NFR-6): point to this layer for the cost model and controls; state the cost ratio target.
- PRD §8: add unit-economics capture to POC acceptance so production sizing and pricing start from measured numbers.
