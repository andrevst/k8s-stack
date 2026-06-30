# Scenario Notes - Tenancy Model and Cluster Scope

> Refinement notes recorded after the first draft of [PRD.md](./PRD.md) and [ARCHITECTURE.md](./ARCHITECTURE.md). Those two artifacts are unchanged. This file records two scenario decisions to fold into the next revision of the main docs.

| Field | Value |
|-------|-------|
| Status | Refinement, pending fold-in |
| Date | 2026-06-25 |
| Affects | ARCHITECTURE §3, §4, §7, §8.1, §8.2; PRD §3, §4, §6 |

---

## 1. What changed from the first draft

The first draft assumed tenant = internal team and treated cluster scope loosely. Two clarifications:

- **Tenancy dimension is the monitored service, not the team.** A tenant is a service (or service group) that ships telemetry, identified server-side. Teams consume data across the services they own; they are a query/permission concern in Grafana, not the storage tenant key.
- **The cluster is a dedicated observability and cluster-management platform.** It runs the LGTM stack and the tooling needed to operate the cluster. It does not run any monitored application workload. The monitored services live elsewhere (ECS Fargate, ECS Anywhere, EC2, other EKS/kops clusters, separate accounts).

This differs from a platform where clusters host both the applications and a co-located observability hub. Here the cluster is single-purpose. The consequences below follow from that.

## 2. Tenancy model: tenant = service

### Decision

Each monitored service maps to a tenant identified by `X-Scope-OrgID` across Mimir, Loki, and Tempo. The OTel gateway derives the tenant from resource attributes (`service.namespace` and/or `service.name`, optionally combined with `deployment.environment` and source account), not from the team that owns the service.

### Why this matters

- A service is the natural unit of ingest, limits, retention, and correlation. Metrics, logs, and traces for one service share a `service.name`, so they land in the same tenant and correlate cleanly.
- Ownership changes (a team reorg, a service handed to another team) become a Grafana permission change, not a data re-tenanting exercise.

### Tenant cardinality risk and the grouping rule

Tenant-per-service can produce a large number of tenants. Each tenant carries per-tenant overhead in Mimir/Loki/Tempo (limits, index, ruler groups). Bound it:

- Group low-volume or closely related services into a tenant by domain or bounded context. Reserve a dedicated tenant for high-volume or sensitive services.
- Treat the tenant key as a deliberate label, set at the gateway, not a free-for-all from whatever attribute an SDK happens to send.
- Decide environment handling explicitly: either separate tenants per environment (`svc-a-prod`, `svc-a-staging`) or one tenant with an `environment` label. Per-environment tenants give cleaner retention and limit isolation; the label approach keeps tenant count lower. Default to per-environment tenants for production-critical services.

### Tenant key derivation (at the OTel gateway)

```mermaid
flowchart LR
  src["Service telemetry (OTLP)"] --> gw["OTel gateway"]
  gw -->|"read service.namespace + deployment.environment"| map["Tenant mapping policy"]
  map -->|"set X-Scope-OrgID"| route["Route to Mimir / Loki / Tempo"]
```

The gateway owns the mapping policy so a misconfigured source cannot pick its own tenant. The mapping (service to tenant, environment handling, group memberships) lives in Git.

### Grafana and access

- Grafana access stays team-scoped (SSO groups), but a team's scope is now a set of service tenants, not a single tenant. Use Grafana datasource per tenant plus folder/permission mapping so a team sees the services it owns.
- This separates storage isolation (server-side, per service via `X-Scope-OrgID`) from human access control (Grafana, per team). The two no longer have to be the same shape.

### Per-tenant configuration template

One Git-managed template per tenant, applied through GitOps:

| Setting | Scope |
|---------|-------|
| Ingestion rate / burst | per service tenant |
| Max active series / streams / spans | per service tenant |
| Retention (metrics/logs/traces) | per service tenant, can override the platform default |
| Ruler groups (recording/alerting) | per service tenant |
| Grafana folder + team permission | per owning team |

Onboarding a service is one PR: add the tenant entry, its limits/retention, the gateway mapping rule, and the Grafana permission binding.

## 3. Cluster scope: observability plus cluster-management tooling only

### Decision

The cluster runs two classes of workload and nothing else:

1. **Observability stack**: Mimir, Loki, Tempo, Grafana, the OTel gateway, Alertmanager.
2. **Cluster-management tooling**: the add-ons needed to run and operate this cluster.

No monitored application workload runs here. The cluster is a platform, not a tenant host.

### Workload inventory

```mermaid
flowchart TB
  subgraph cluster["Dedicated observability + management cluster"]
    subgraph obs["Observability stack"]
      O1["Mimir"]; O2["Loki"]; O3["Tempo"]; O4["Grafana"]; O5["OTel gateway"]; O6["Alertmanager"]
    end
    subgraph mgmt["Cluster-management tooling"]
      M1["ArgoCD (GitOps)"]; M2["Karpenter (nodes)"]; M3["cert-manager"]; M4["AWS LB Controller"]; M5["ExternalDNS"]; M6["External Secrets"]; M7["Headlamp (UI)"]; M8["Metrics Server"]
    end
    subgraph opt["Operational add-ons (optional, scoped to this cluster)"]
      P1["Backup (Velero)"]; P2["Policy (Kyverno/OPA Gatekeeper)"]; P3["Cost (OpenCost)"]; P4["Self-monitoring agent"]
    end
  end
  note["No monitored application workloads run in this cluster"]
```

The "cluster tools needed to manage it" line in the brief maps to the `mgmt` and `opt` groups above. Policy, backup, and cost tooling are optional but in scope for managing this cluster; they are not there to manage the monitored estate.

### Consequences of the single-purpose cluster

| Area | Consequence |
|------|-------------|
| Node pools | No application-workload pool. Pools are system (management add-ons), stateful (LGTM ingesters/compactors), elastic (queriers, gateway, distributors). Matches ARCHITECTURE §7.2; the point is there is no fourth pool for tenant apps. |
| Sizing | Capacity is driven entirely by telemetry volume (active series, log GB/day, spans/sec), never by application load. Simpler to forecast. |
| Security boundary | Blast radius is observability data and platform tooling only. A compromised node here does not sit next to monitored business workloads. Tenant isolation is logical (LGTM data partition), not Kubernetes namespace or network isolation between apps. |
| Namespaces | Namespaces partition platform components (one per LGTM component and add-on), not tenants. Do not create a namespace per monitored service. |
| Upgrades / maintenance | One workload class to reason about. Cluster and add-on upgrades do not risk application availability, only observability availability. |
| Self-monitoring | The cluster must monitor itself without depending solely on itself. Run a small self-monitoring agent that can alert through an independent path (for example a lightweight external check or a second region) so a platform outage is still detectable. Note this as a gap to close. |
| Access model | Cluster access (EKS Access Entries + IAM Identity Center, ARCHITECTURE ADR-6) is for platform operators and the teams using Grafana/Headlamp. Monitored-service teams do not need cluster RBAC; they get data access through Grafana only. |

### Self-monitoring caveat (new risk)

A single-purpose observability cluster that monitors everything else still has to answer "who watches the watcher." If the cluster degrades, its own alerts may not fire. Add to the risk register (ARCHITECTURE §11): keep an independent heartbeat and alert path for the platform itself, outside this cluster.

## 4. Net difference from the prior platform

| Aspect | Prior platform | This platform |
|--------|----------------|----------------|
| Cluster purpose | Hosts applications; observability co-located in a hub | Dedicated to observability + cluster management; no app workloads |
| Tenant key | Team / namespace running real workloads | Monitored service (or service group), set at the gateway |
| Isolation type | Namespace + network isolation between workloads | Logical data partition in LGTM; namespaces are for platform components |
| Sizing driver | Application load + telemetry | Telemetry volume only |
| Team access vs storage tenant | Same shape (team owns namespace) | Decoupled: storage tenant = service, access = team in Grafana |

## 5. Fold-in checklist for the next doc revision

- ARCHITECTURE §8.1: rewrite tenancy from "one tenant per team" to "one tenant per service, set at the gateway," add the grouping rule and environment-handling decision.
- ARCHITECTURE §3 / §4: state the cluster is single-purpose (observability + management), no monitored app workloads.
- ARCHITECTURE §7.2: add the explicit note that there is no application-workload node pool.
- ARCHITECTURE §11: add the self-monitoring risk and the tenant-cardinality risk.
- PRD §3 / §4: separate "owning team" (access) from "service tenant" (storage), and state the cluster scope boundary.
- PRD §6: tie per-tenant limits and retention to services, not teams.
