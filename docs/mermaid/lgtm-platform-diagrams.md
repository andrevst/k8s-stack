# Mermaid Diagrams - LGTM Observability Platform

## Overview

Central LGTM observability platform (Mimir, Loki, Tempo, Grafana) deployed on Amazon EKS in a dedicated observability account. The platform collects metrics, logs, and traces from a multi-account, multi-runtime AWS estate via private OTLP ingest over PrivateLink. Infrastructure is managed through five blast-radius Terraform modules, with GitOps (ArgoCD app-of-apps) owning everything inside the cluster and Atlantis driving PR-gated Terraform applies on the AWS side.

## Identified Elements

### Infrastructure Flows
- Terraform module dependency chain with blast-radius ordering
- Karpenter node pool topology and workload placement
- OTLP telemetry ingest path across account boundaries
- S3 signal storage with per-component IRSA scoping
- Aurora Serverless v2 backing Grafana state

### GitOps Flows
- Atlantis PR automation for Terraform (AWS side)
- ArgoCD app-of-apps reconciliation (in-cluster side)
- Alert rule lifecycle from Git to Alertmanager

### Access and Identity Flows
- EKS access control via IAM Identity Center and Access Entries
- IRSA vs Pod Identity per-component AWS credential binding
- External Secrets Operator syncing from Secrets Manager

### Observability Flows
- Multi-tenant routing via X-Scope-OrgID header enforcement
- Cross-signal correlation path (metric exemplar to trace to logs)

---

## Diagrams

### 1. Terraform Module Blast-Radius Chain

This diagram shows the five Terraform modules ordered by blast radius, the resources each owns, and why the boundaries exist. For an SRE or platform engineer, this answers the critical question before any change: which module do I touch, and what else can break? The network layer sits at the top because a VPC rebuild destroys everything below it; k8s-access sits at the bottom because access changes are frequent, small, and isolated.

```mermaid
flowchart TB
  net["network module\nVPC, subnets, NAT gateways\nVPC endpoints, routing tables"]
  eks["eks module\nEKS control plane, IAM/OIDC\ncore add-ons, bootstrap node group\nKarpenter plumbing (SQS, EventBridge)"]
  data["data module\nS3 buckets (metrics, logs, traces, ruler)\nIRSA roles, Aurora Serverless v2\nlifecycle policies"]
  dns["dns module\nRoute53 private hosted zone (obs.internal)\ncert-manager IRSA, ExternalDNS IRSA"]
  access["k8s-access module\nEKS Access Entries\nIAM Identity Center mappings"]

  net -->|"cluster lives inside the VPC"| eks
  net -->|"buckets route via VPC gateway endpoint"| data
  net -->|"zone lives in the account VPC"| dns
  eks -->|"OIDC provider backs IRSA roles"| data
  eks -->|"cluster name anchors access entries"| access
  dns -->|"zone shared with access configs"| access

  style net fill:#b85c38,color:#fff
  style eks fill:#b85c38,color:#fff
  style data fill:#c8963e,color:#fff
  style dns fill:#8aab5b,color:#fff
  style access fill:#4a8f6f,color:#fff
```

**Notes**:
- Each module has its own S3 state key; a plan on one module never locks another.
- Destroy order is the reverse of this graph: access, dns, data, eks, network.
- The `data` module is intentionally independent of `eks` so S3 and Aurora survive a cluster rebuild.

---

### 2. GitOps Delivery Flow - Two Planes

This diagram shows the two GitOps planes running in parallel: Atlantis driving Terraform for AWS resources (PR comment workflow), and ArgoCD driving Helm releases for in-cluster workloads. The seam between them is explicit: the only thing that crosses from Terraform to ArgoCD is names and role ARNs passed as Helm values. This is the most operationally critical boundary in the platform - understanding it prevents the most common class of drift and ordering failures.

```mermaid
flowchart TB
  git["Git repository"]

  subgraph tf_plane["Terraform plane (AWS side)"]
    pr_tf["Pull request\n(terraform/ change)"]
    atlantis["Atlantis server\n(ECS Fargate, mgmt account)"]
    tf_plan["terraform plan\n(posted as PR comment)"]
    tf_apply["atlantis apply\n(after approval + mergeable)"]
    aws_res["AWS resources\nVPC, EKS, S3, Aurora\nIAM, Route53"]
  end

  subgraph gitops_plane["GitOps plane (in-cluster side)"]
    pr_k8s["Pull request\n(gitops/ change)"]
    argocd["ArgoCD\n(root app-of-apps)"]
    child_apps["Child Applications\nMimir, Loki, Tempo, Grafana\nadd-ons, Karpenter pools"]
    helm_rel["Helm releases\n(in-cluster workloads)"]
  end

  seam["Terraform outputs\n(cluster name, role ARNs)\n-> Helm values"]

  git --> pr_tf
  git --> pr_k8s

  pr_tf --> atlantis
  atlantis --> tf_plan
  tf_plan -->|"reviewer approves"| tf_apply
  tf_apply --> aws_res
  aws_res --> seam

  pr_k8s --> argocd
  argocd --> child_apps
  child_apps --> helm_rel
  seam -->|"values.yaml per env"| child_apps
```

**Notes**:
- Atlantis runs outside the managed cluster; a failed apply cannot take down the fix path.
- The first apply per environment is manual (cluster does not exist yet); every subsequent change goes through Atlantis PRs.
- ArgoCD Application destinations are always explicit cluster names, never the in-cluster URL, to prevent mis-targeting.

---

### 3. OTLP Telemetry Ingest Path

This diagram traces the full ingest path from an application in a monitored account to storage in S3, crossing the AWS account boundary over PrivateLink. For SREs responding to ingest failures or debugging missing data, this diagram shows every hop that can fail: the edge agent, the PrivateLink endpoint, the NLB, the OTel gateway (where the tenant header is set), and the LGTM distributor. The tenant header set at the gateway is the enforcement point for multi-tenancy.

```mermaid
flowchart LR
  subgraph src_acct["Monitored account"]
    app["Application\n(OTel SDK)"]
    adot["ADOT / OTel agent\n(sigv4 auth, OTLP/gRPC)"]
    vpc_ep["VPC interface endpoint\n(PrivateLink consumer)"]
  end

  subgraph obs_acct["Observability account"]
    nlb["Private NLB\n(PrivateLink endpoint service)"]
    gw["OTel Collector gateway\n(sets X-Scope-OrgID\nfrom service.namespace\n+ deployment.environment)"]

    subgraph lgtm_write["LGTM write path"]
      mdist["Mimir distributor\n-> ingester -> S3 metrics"]
      ldist["Loki distributor\n-> ingester -> S3 logs"]
      tdist["Tempo distributor\n-> ingester -> S3 traces"]
    end
  end

  app -->|"OTLP (metrics/logs/traces)"| adot
  adot -->|"OTLP/gRPC TLS"| vpc_ep
  vpc_ep -->|"PrivateLink"| nlb
  nlb --> gw
  gw -->|"remote-write"| mdist
  gw -->|"Loki push"| ldist
  gw -->|"OTLP"| tdist
```

**Notes**:
- The gateway enforces the tenant header server-side; a misconfigured agent cannot write into another team's tenant.
- ECS Anywhere and on-prem hosts reach the same NLB over Direct Connect or VPN into a connected VPC.
- Required resource attributes for correct routing: `service.name`, `service.namespace`, `deployment.environment`, `trace_id`.

---

### 4. Multi-Tenancy Routing Model

This diagram shows how a single telemetry stream from an application is routed to the correct tenant across all three signals, and how Grafana enforces per-team query isolation. For a platform engineer onboarding a new service, this shows exactly what needs to be set and where it is enforced. For a security review, it shows that tenant isolation is server-side, not client-configured.

```mermaid
flowchart TB
  sdk["OTel SDK\nservice.namespace=payments\ndeployment.environment=prod"]

  subgraph gw["OTel gateway (enforcement point)"]
    header["X-Scope-OrgID\n= payments-prod"]
  end

  subgraph backends["LGTM backends (auth_enabled=true)"]
    mimir["Mimir\ntenant: payments-prod\nlimits: series, rate, retention"]
    loki["Loki\ntenant: payments-prod\nlimits: streams, rate, retention"]
    tempo["Tempo\ntenant: payments-prod\nlimits: spans/sec, retention"]
  end

  subgraph grafana["Grafana"]
    org["Team org / folder\ndatasources pinned\nto payments-prod tenant"]
    query["PromQL / LogQL / TraceQL\nwith tenant scope enforced"]
  end

  sdk -->|"OTLP"| gw
  gw --> header
  header --> mimir
  header --> loki
  header --> tempo
  mimir -->|"tenant-scoped query"| org
  loki -->|"tenant-scoped query"| org
  tempo -->|"tenant-scoped query"| org
  org --> query
```

**Notes**:
- `auth_enabled: true` on Mimir, Loki, and Tempo rejects any request without `X-Scope-OrgID`.
- Per-tenant overrides set ingestion rate, max active series or streams, query limits, and retention independently.
- A tenant onboarding PR adds: limits config, Grafana org/folder, datasources, and the service-to-owner mapping used for cost allocation.

---

### 5. Karpenter Node Pool Topology

This diagram maps the three Karpenter node pools to their capacity types and the workloads assigned to each. For an SRE handling a Spot interruption or a capacity event, this is the first thing to check: which pool was hit, and what class of workload is at risk. The key insight is that the stateful/elastic split is a safety boundary, not just a cost boundary.

```mermaid
flowchart TB
  subgraph system_pool["system pool - On-Demand"]
    sys_wl["ArgoCD\nKarpenter controller\nCluster controllers\nCoreDNS, metrics-server\ncert-manager, ExternalDNS\nExternal Secrets Operator\nHeadlamp"]
  end

  subgraph stateful_pool["stateful pool - On-Demand"]
    stat_wl["Mimir ingesters\nLoki ingesters\nTempo ingesters\nMimir / Loki compactors\nGrafana pods\n(Aurora is external)"]
  end

  subgraph elastic_pool["elastic pool - Spot (On-Demand fallback)"]
    el_wl["OTel gateway\nMimir distributor + querier\nLoki distributor + querier\nTempo distributor + querier\nTempo metrics-generator\nMimir ruler / Loki ruler"]
  end

  s3[("S3 - signal buckets")]

  stat_wl -->|"flush blocks on drain\n(PodDisruptionBudget +\ngraceful shutdown)"| s3
  el_wl -->|"stateless, restart-tolerant\nreads S3 for historical data"| s3

  karpenter["Karpenter\n(SQS interruption handler\ndrains Spot node\nahead of 2-min window)"]
  karpenter -.->|"manages"| system_pool
  karpenter -.->|"manages"| stateful_pool
  karpenter -.->|"manages"| elastic_pool
```

**Notes**:
- Ingesters carry `do-not-disrupt` annotations; Karpenter will not consolidate a node running an ingester unless it can safely drain.
- The elastic pool provides the primary cost lever: queriers, distributors, and the OTel gateway can be interrupted and rescheduled without data loss.
- Karpenter's interruption handler reads the SQS queue fed by EventBridge Spot notices, giving proactive drain instead of sudden node disappearance.

---

### 6. EKS Access Control Model

This diagram shows how human access to the cluster flows from IAM Identity Center through EKS Access Entries to Kubernetes RBAC. For a security engineer or platform team lead, this is the full access chain: where identities originate, how they map to cluster permissions, and how changes are reviewed. The diagram also shows why aws-auth is not used: the lockout risk is eliminated by making the AWS API (not a Kubernetes ConfigMap) the source of truth.

```mermaid
flowchart LR
  idp["Corporate IdP\n(SAML / OIDC)"]

  subgraph sso["IAM Identity Center"]
    ps_admin["Permission set: admin\n(platform engineers)"]
    ps_eng["Permission set: engineer\n(app engineers)"]
    ps_viewer["Permission set: viewer\n(SRE review)"]
  end

  subgraph tf_access["k8s-access module\n(Terraform, reviewed via Atlantis PR)"]
    ae_admin["aws_eks_access_entry\n+ AmazonEKSClusterAdminPolicy"]
    ae_eng["aws_eks_access_entry\n+ AmazonEKSEditPolicy\n(namespace-scoped)"]
    ae_viewer["aws_eks_access_entry\n+ AmazonEKSViewPolicy"]
  end

  subgraph cluster["EKS cluster"]
    rbac["Kubernetes RBAC\n(from access policy)"]
    kubectl["kubectl / k9s / Headlamp"]
  end

  idp --> sso
  ps_admin --> ae_admin
  ps_eng --> ae_eng
  ps_viewer --> ae_viewer
  ae_admin --> rbac
  ae_eng --> rbac
  ae_viewer --> rbac
  rbac --> kubectl
```

**Notes**:
- Engineers authenticate via `aws eks update-kubeconfig` after assuming their Identity Center role; no manual kubeconfig generation.
- Named kubeconfigs per cluster are required; automation fails fast on a cluster name mismatch to prevent cross-cluster commands.
- Access changes go through an Atlantis PR, keeping them peer-reviewed and auditable in Git alongside the rest of IAM.

---

### 7. In-Cluster AWS Authentication (IRSA and Pod Identity)

This diagram shows how in-cluster components obtain AWS credentials without static keys, covering both the current IRSA model and the Pod Identity migration target. For a platform engineer cloning the platform to a new account, this diagram clarifies which components require OIDC-embedded trust (IRSA) and which can use the portable association model (Pod Identity), and why mixing them is intentional and supported.

```mermaid
flowchart TB
  subgraph pod_identity["Pod Identity (new workloads)"]
    pi_agent["Pod Identity Agent\n(DaemonSet add-on)"]
    pi_assoc["aws_eks_pod_identity_association\n(role ++ namespace/SA pair)\nno cluster URL in trust policy"]
    pi_role["IAM role\n(reusable across clusters)"]
  end

  subgraph irsa["IRSA (retained for Fargate + legacy charts)"]
    oidc["OIDC provider\n(cluster issuer URL baked\ninto role trust policy)"]
    sa_annot["ServiceAccount annotation\n(role ARN)"]
    irsa_role["IAM role\n(trust: specific cluster OIDC)"]
  end

  subgraph components["In-cluster components"]
    lgtm_pods["Mimir / Loki / Tempo\n(S3 bucket access)"]
    controllers["LB controller, ExternalDNS\ncert-manager, ESO\n(Route53, ACM, Secrets Manager)"]
    karpenter_ctrl["Karpenter controller\n(EC2 API, SQS, EventBridge)"]
    fargate_pods["Fargate pods\n(if any - IRSA only)"]
  end

  pi_agent -->|"vends credentials\nto pod on same node"| lgtm_pods
  pi_assoc --> pi_role
  pi_role --> lgtm_pods
  pi_role --> controllers
  pi_role --> karpenter_ctrl

  oidc --> irsa_role
  sa_annot --> irsa_role
  irsa_role --> fargate_pods
```

**Notes**:
- Pod Identity removes the need to update every IAM role trust policy when cloning to a new cluster; one association per cluster is enough.
- IRSA stays for Fargate-scheduled pods (Pod Identity is EC2-only) and any chart version not yet supporting Pod Identity.
- S3 access is least-privilege per component: Mimir's role covers only `obs-mimir-*`; Loki's role covers only `obs-loki-*`.

---

### 8. Cross-Signal Correlation Path

This diagram traces the correlation chain that connects a Grafana metric panel to a distributed trace to its log lines, all within the same UI session. For SREs doing incident investigation, this is the daily workflow: a latency spike on a metric panel, one click to the causative trace, one more click to the logs from that trace span. Understanding the prerequisites (exemplars, consistent trace_id labels, Tempo metrics-generator) tells a platform engineer exactly what must be configured correctly at each layer.

```mermaid
flowchart LR
  subgraph sources["At the source (OTel SDK)"]
    sdk_attr["resource attributes\nservice.name\ntrace_id (propagated)\nservice.namespace"]
  end

  subgraph mimir_path["Mimir (metrics)"]
    exemplar["metric sample\n+ exemplar (trace_id embedded)"]
    span_metrics["span metrics from\nTempo metrics-generator\n(RED: rate, errors, duration)"]
  end

  subgraph tempo_path["Tempo (traces)"]
    trace["trace spans\n(trace_id, span_id\nservice.name)"]
  end

  subgraph loki_path["Loki (logs)"]
    log_stream["log stream\nlabels: service.name\ntrace_id attribute"]
  end

  subgraph grafana_ui["Grafana (query UI)"]
    metric_panel["metric panel\n(PromQL)"]
    trace_view["trace waterfall\n(TraceQL)"]
    log_view["log stream\n(LogQL)"]
  end

  sdk_attr --> exemplar
  sdk_attr --> trace
  sdk_attr --> log_stream
  trace -->|"metrics-generator\nemits span metrics"| span_metrics
  span_metrics --> metric_panel
  exemplar --> metric_panel
  metric_panel -->|"click exemplar\n(trace_id link)"| trace_view
  trace_view -->|"span link\nto trace_id in Loki"| log_view
  trace --> trace_view
  log_stream --> log_view
```

**Notes**:
- Exemplars embed a trace_id into Prometheus-compatible metric samples; Grafana renders them as clickable dots on the metric graph.
- Tempo's metrics-generator produces RED metrics for services that emit traces but no explicit Prometheus metrics, filling the observability gap.
- Consistent `trace_id` on log streams is the single most important SDK configuration for this correlation to work end-to-end.
