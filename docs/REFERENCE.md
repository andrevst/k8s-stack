# Platform Design Reference

Architectural and design guidelines for the central LGTM observability platform on EKS. Each section covers what the component or pattern is, why the platform uses it, what the alternatives were, and where the decision is recorded. Links to ADRs in [ARCHITECTURE.md](./ARCHITECTURE.md) are provided for full context and rationale.

---

## 1. Observability Stack (LGTM)

### Grafana Mimir

[Official docs](https://grafana.com/docs/mimir/latest/) | [Helm chart](https://grafana.com/docs/helm-charts/mimir-distributed/latest/)

Grafana Mimir is a horizontally scalable metrics backend compatible with the Prometheus query API (PromQL). It stores all data on object storage (S3) and splits the write path from the read path into discrete, independently scalable services: distributors receive remote-write traffic and shard it by series hash; ingesters buffer recent data in memory and periodically flush blocks to S3; queriers serve PromQL against both in-memory ingester data and historical S3 blocks via store-gateways; compactors merge and downsample blocks in the background. This architecture lets each component scale on its own curve: read-path components scale under query load, write-path components scale under ingest load, without either side constraining the other.

The platform runs Mimir in distributed (microservices) mode using the `mimir-distributed` Helm chart. Each backend gets its own S3 bucket (`obs-mimir-blocks-<env>`, `obs-mimir-ruler-<env>`) with lifecycle policies tiering objects to S3 IA after 30 days and expiring them at the per-tenant retention limit (default 13 months). Multi-tenancy is enforced through `auth_enabled: true`, which requires every ingest and query request to carry an `X-Scope-OrgID` header. The OTel gateway sets this header server-side from the source's resource attributes, so individual apps cannot write into a tenant they do not own.

The ruler component evaluates recording rules and alerting rules stored in the ruler bucket, which means alert definitions are managed declaratively from Git and pushed to the cluster via ArgoCD, not edited in Grafana's UI. Mimir's metrics-generator (via Tempo integration) also provides RED metrics for services that emit traces but not explicit Prometheus metrics, closing the observability gap for teams that instrument with traces first.

---

### Grafana Loki

[Official docs](https://grafana.com/docs/loki/latest/) | [AWS deployment guide](https://grafana.com/docs/loki/latest/setup/install/helm/deployment-guides/aws/)

Grafana Loki aggregates logs indexed by metadata labels rather than by full-text indexing. Where Elasticsearch indexes every word in every log line (creating large, expensive indexes), Loki stores the raw log chunks on S3 and indexes only the label set attached to each stream. This design makes Loki significantly cheaper to operate at scale: storage costs align with the volume of log data rather than with the cardinality of the text. Queries run as LogQL expressions that filter by label first, then scan the matching chunk data. The trade-off is that ad-hoc full-text search across unlabeled content is slower than Elasticsearch; this is acceptable for structured logs from well-labeled services.

Loki runs in distributed mode on this platform: distributors receive push traffic and shard streams; ingesters buffer and flush chunks to S3 (`obs-loki-chunks-<env>`); queriers serve LogQL against S3 chunks via the TSDB index; compactors manage the index. The platform's migration path uses Fluent Bit as a bridge that reads from existing Elasticsearch sources and pushes into Loki, allowing teams to query logs in both systems during the transition. Once a team's OTel instrumentation covers its log output, the Elasticsearch bridge for that team is decommissioned. Log retention defaults to 30 days per tenant, configured as a per-tenant Loki override.

Cross-signal correlation is Loki's primary advantage over standalone log aggregators on this platform. Grafana links trace spans to their corresponding Loki log streams via the shared `trace_id` attribute, so an engineer investigating a Tempo trace can jump directly to the logs emitted during that trace's execution. This correlation requires that services set consistent `trace_id` labels on their log streams, which the OTel SDK propagates automatically when the log appender is wired to the active trace context.

---

### Grafana Tempo

[Official docs](https://grafana.com/docs/tempo/latest/) | [Helm chart](https://grafana.com/docs/helm-charts/tempo-distributed/latest/)

Grafana Tempo is a distributed tracing backend that stores trace data on object storage (S3) with no secondary index. Unlike Jaeger or Zipkin, which require Elasticsearch or Cassandra as an index store, Tempo trades index-free storage (traces are retrieved by ID from S3 or from a Parquet-based object index) for simplicity and cost at scale. TraceQL, Tempo's query language, allows span-level filtering and aggregation across the trace store. The platform uses the `tempo-distributed` Helm chart with a dedicated S3 bucket (`obs-tempo-traces-<env>`) and a 14-day default retention window.

Tempo's metrics-generator is a core reason this platform chose it over alternatives. The metrics-generator processes incoming trace spans and emits two derived signal types into Mimir: span metrics (request rate, error rate, duration percentiles per service pair) and service graphs (a dependency map derived from parent-child span relationships). This means teams that instrument with traces automatically get RED metrics in Grafana dashboards and service dependency graphs, even if they have not yet added explicit Prometheus instrumentation. For a platform serving multiple teams at different instrumentation maturity levels, this closes a meaningful observability gap.

Trace-to-logs and trace-to-metrics correlation connects Tempo to the rest of the LGTM stack. Tempo returns exemplars (trace IDs embedded in metric samples), which Grafana renders as clickable links on metric panels. An engineer can click a spike on a latency graph to open the specific trace that caused it, then jump from a trace span to the log lines emitted during that span, all within Grafana. This correlation path requires consistent `service.name` and `trace_id` resource attributes set by OTel SDKs at the source.

---

### Grafana

[Official docs](https://grafana.com/docs/grafana/latest/) | [Datasource provisioning](https://grafana.com/docs/grafana/latest/administration/provisioning/)

Grafana is the unified query and visualization layer for the platform. It connects to Mimir (PromQL), Loki (LogQL), and Tempo (TraceQL) as datasources and renders metrics panels, log streams, and trace waterfalls in a single interface. Grafana also hosts the alerting pipeline: alert rules reference Mimir or Loki datasources, route through Alertmanager, and notify via Slack or PagerDuty. On this platform, datasources, alert rules, and dashboards are all provisioned declaratively from Git via ArgoCD, so the Grafana UI is read/write for end users but its configuration is fully reproducible from Git.

Grafana maintains stateful data in a relational database: user preferences, dashboard versions, alert history, datasource credentials, and API keys. The platform backs this with Aurora Serverless v2 (Postgres) rather than an in-cluster volume for three concrete reasons. First, Grafana reads its admin credential only on first initialization; if a cluster is rebuilt and Grafana finds an existing persistent volume, it skips init and never re-reads the credential, creating an unrecoverable login state. Aurora survives cluster rebuilds independently. Second, a high-availability Grafana deployment with `replicas: 2` needs a volume with `ReadWriteMany` access mode; EBS volumes are `ReadWriteOnce` and cannot be mounted by two pods simultaneously. Third, EBS-backed disaster recovery requires manual snapshot management, while Aurora provides automated backups and point-in-time recovery natively. Human access to Grafana is via OIDC SSO through IAM Identity Center - no shared admin credentials exist in the platform.

The platform serves Grafana behind an internal Application Load Balancer with an ACM TLS certificate and SSO enforcement. This means Grafana is only reachable to authenticated users inside the corporate network or VPN; there is no public Grafana endpoint. Team access is scoped through Grafana organizations or folder-level permissions mapped to IAM Identity Center groups, so team A's engineers query only team A's tenant datasource.

---

## 2. Telemetry Collection

### OpenTelemetry Collector (gateway)

[Official docs](https://opentelemetry.io/docs/collector/) | [ADR-7](./ARCHITECTURE.md#adr-7-telemetry-collector)

The OpenTelemetry Collector is a vendor-neutral agent and gateway for receiving, processing, and exporting telemetry in OTLP (OpenTelemetry Protocol). In this platform, the Collector runs in two roles. At the edge, it runs as a per-host daemon or ECS sidecar that receives telemetry from the application's OTel SDK and exports it over OTLP/gRPC to the central gateway. Inside the cluster, it runs as a horizontally scaled, stateless gateway that receives OTLP from the private ingest endpoint, enforces the `X-Scope-OrgID` tenant header based on the source's `service.namespace` and `deployment.environment` attributes, and fans out to Mimir (remote-write), Loki (push), and Tempo (OTLP). The gateway is stateless by design and scales on the elastic Karpenter node pool under load.

The Collector was chosen over Grafana Alloy as the standard gateway because it has the broadest contrib component ecosystem, which keeps the platform from being locked into a Grafana-specific configuration format. Alloy uses a block-based HCL config syntax rather than standard OTel YAML pipelines, which would make gateway configs non-portable to non-Grafana stacks. Alloy is an acceptable alternative at edges where teams prefer the tighter LGTM integration. ADOT (AWS Distro for OpenTelemetry) is the preferred choice at AWS sources (ECS tasks, EC2 instances) because it ships validated IAM/sigv4 authentication helpers and pre-built task definition templates; it is the same Collector binary underneath, just with AWS-validated defaults.

The platform enforces a small set of required resource attributes at the SDK level: `service.name`, `service.namespace`, `deployment.environment`, and `trace_id` (via SDK propagation). These attributes drive tenant routing at the gateway (the gateway derives `X-Scope-OrgID` from namespace and environment), cross-signal correlation in Grafana (trace_id links traces to logs), and FinOps attribution (per-tenant ingest metrics in Mimir). Teams that set these attributes consistently get correct tenant isolation and full correlation with no additional gateway configuration.

| Criterion | OTel Collector | Grafana Alloy | ADOT |
|-----------|---------------|---------------|------|
| Config format | YAML pipelines | Block-based HCL | OTel YAML |
| Contrib ecosystem | Largest | Smaller, Grafana-tuned | OTel subset + AWS extensions |
| AWS source fit | Good | Good | Best (ECS/EC2 recipes, IAM auth) |
| Vendor neutrality | Highest | Grafana-leaning | AWS-leaning |
| Best role on this platform | In-cluster gateway | Edge (optional) | AWS sources (ECS, EC2) |

---

### AWS Distro for OpenTelemetry (ADOT)

[Official site](https://aws-otel.github.io/) | [Cross-account ECS guide](https://aws.amazon.com/blogs/opensource/using-aws-distro-for-opentelemetry-collector-for-cross-account-metrics-collection-on-amazon-ecs/)

ADOT is the AWS-supported distribution of the OpenTelemetry Collector. It packages the same core binary with AWS-validated ECS task definitions, EC2 systemd unit templates, IAM-based authentication with sigv4 signing, and native integration with Amazon Managed Prometheus and CloudWatch. On this platform, ADOT runs at the collection tier inside each monitored AWS account - as an ECS sidecar on Fargate tasks, as a standalone ECS service for EC2-based services, or as a systemd daemon on bare EC2 hosts. ADOT authenticates to the central OTel gateway using IAM (sigv4 over HTTPS with TLS) via the host or task's IAM role, with no static credentials.

The reason for using ADOT at the edge rather than a plain OTel Collector is operational: AWS publishes maintained task definitions and AMI configurations for ADOT, which reduces the per-account setup to pulling a published image and attaching an IAM policy. For cross-account telemetry export, ADOT ships a specific recipe that handles sigv4 signing to the central NLB endpoint, which is exactly the network path this platform uses via PrivateLink. The community Collector works just as well technically, but ADOT's AWS-tested defaults make it a lower-friction starting point for source account onboarding.

---

## 3. Delivery and Configuration

### ArgoCD

[Official docs](https://argo-cd.readthedocs.io/en/stable/) | [ADR-1](./ARCHITECTURE.md#adr-1-gitops-engine)

ArgoCD is a Kubernetes-native continuous delivery engine that watches a Git repository and reconciles its declared state into a target cluster. It operates on a hub-and-spoke model: a central ArgoCD instance manages one or more registered clusters through explicit cluster credentials. This platform uses the app-of-apps pattern: a single root Application in Git points to a directory containing one child Application manifest per platform component (Mimir, Loki, Tempo, Grafana, each add-on). ArgoCD reconciles the root, which creates all child Applications, which in turn reconcile their respective Helm releases. This structure gives a single entry point for platform state and makes the full component inventory visible in the ArgoCD UI.

ArgoCD was chosen over Flux CD based on two factors: the team has prior ArgoCD operating experience, and ArgoCD ships a first-party web dashboard that teams can use to inspect sync status without needing `kubectl`. Flux is equally capable and is the better fit for teams that want a lighter footprint and image automation, but it has no first-party UI, requiring pairing with Headlamp or another tool. For a multi-team platform where application teams need visibility into deployment status, ArgoCD's UI adds real value.

A specific guardrail carried from prior operating experience: every ArgoCD Application must specify an explicit `destination.name` (the registered cluster name), never `server: https://kubernetes.default.svc` (the in-cluster URL). On the prior platform, an in-cluster destination plus a manual apply against the wrong ArgoCD instance caused an entire app tree to reconcile into the wrong cluster, causing an outage. The explicit cluster name is verified against the registered cluster list, making the target unambiguous regardless of which ArgoCD instance handles the sync.

| Criterion | ArgoCD | Flux CD |
|-----------|--------|---------|
| Model | Hub-and-spoke, central instance | Per-cluster controllers, GitOps Toolkit |
| First-party UI | Yes, web dashboard | No (pair with Headlamp or Capacitor) |
| Multi-cluster | ApplicationSet + app-of-apps | Per-cluster controller installs |
| Security | Central instance holds all cluster credentials | No central credential store |
| Prior team experience | Yes | No |
| Best for | Multi-team platforms, UI-first operations | Composable, lightweight deployments |

---

### Atlantis

[Official docs](https://www.runatlantis.io/docs/) | [Repo config](https://www.runatlantis.io/docs/repo-level-atlantis-yaml.html) | [ADR-12](./ARCHITECTURE.md#adr-12-terraform-delivery-atlantis)

Atlantis is a self-hosted pull request automation server for Terraform. When a PR modifies Terraform files, the Atlantis webhook automatically runs `terraform plan` and posts the plan output as a PR comment. An engineer reviews the diff and, after approval, comments `atlantis apply` to trigger the apply. Atlantis mirrors the ArgoCD model on the AWS side: Git is the interface, the plan output is the diff reviewed alongside the code, and apply is an explicit gated action. This eliminates unreviewed applies from engineer laptops and concentrates AWS credentials on a single server role rather than distributing them across workstations.

The platform's `atlantis.yaml` configures one project per environment. Because Terraform auto-loads `terraform.tfvars`, no custom workflow with a `-var-file` flag is needed. When a PR modifies a shared module (such as `terraform/modules/network/`), Atlantis autoplans both environments automatically, so the reviewer sees the production blast radius of a module change before merging. Apply requires the PR to be approved, in a mergeable state, and not diverged from the base branch.

Atlantis must not run on a cluster it provisions, because a failed apply could take down the control plane that fixes it. This platform runs the Atlantis server on a small ECS Fargate service or EC2 instance in a separate management account, reachable only from the Git provider's webhooks and the corporate network. The very first `terraform apply` per environment is manual from an admin session (the cluster does not exist yet), and every subsequent change goes through an Atlantis PR.

| Criterion | Atlantis | GitHub Actions | HCP Terraform | Spacelift |
|-----------|----------|---------------|---------------|-----------|
| Plan visibility | Plan on PR comment | Plan buried in job logs | Good UI, plan on PR | Good UI, plan on PR |
| Apply gate | `atlantis apply` after approval | Hand-rolled pipeline gate | Button in UI | Button in UI |
| Credentials | One server role, assume per-env roles | Per-pipeline OIDC role | State and runs leave your account | Runs leave your account |
| Cost | Operate a small container, free | Free; YAML to maintain over time | Per-user pricing | Paid |
| State locking | Project-level PR lock + S3 lock | S3 lock only | Managed | Managed |

---

## 4. Cluster Operations

### Headlamp

[Official docs](https://headlamp.dev/docs/latest/) | [ADR-2](./ARCHITECTURE.md#adr-2-operator-ui)

Headlamp is an open-source, extensible Kubernetes web UI maintained under the Kubernetes SIG-UI working group and hosted in CNCF Sandbox. It provides a modern replacement for the legacy Kubernetes Dashboard, with a plugin model that allows teams to embed custom views and workflows. Because it runs as a pod inside the cluster and is served via a web browser, it is accessible to any team member without installing a desktop application, and it maps directly to EKS Access Entries so the UI shows only the resources each user has permission to see.

The platform serves Headlamp behind the same internal ALB and SSO setup as Grafana. This means Headlamp is available to authenticated team members as a read/operate interface for inspecting pod status, viewing logs, browsing deployments, and reviewing ArgoCD Application states, without requiring `kubectl` or local credentials. Named kubeconfigs per cluster remain a requirement for operator-level access; the Headlamp UI is a complement to kubectl, not a replacement.

Lens was the prior standard for Kubernetes UIs on the team. Its open-source edition was retired when Mirantis acquired the project and moved to a paid, desktop-only model. This makes Lens unsuitable for a shared multi-team platform. Headlamp was chosen as the team-wide web UI; k9s fills the operator daily-driver slot for terminal-first engineers.

| Criterion | Headlamp | k9s | Lens |
|-----------|----------|-----|------|
| Interface | Web browser | Terminal TUI | Desktop app |
| Multi-user / SSO | Yes, served centrally behind SSO | No, per-engineer local install | Per-engineer desktop |
| License | Open source (CNCF Sandbox) | Open source | OSS retired; paid product (Mirantis) |
| Best role | Team-wide cluster browser | Operator keyboard-driven daily driver | Not recommended |

---

### k9s

[GitHub / docs](https://k9scli.io/)

k9s is a terminal user interface for Kubernetes that provides keyboard-driven navigation of cluster resources: pods, namespaces, services, deployments, ConfigMaps, and more. Engineers who work primarily in the terminal use k9s as a faster alternative to constructing individual `kubectl` commands, since it presents a live-updating table of resources and allows actions (logs, exec, delete, describe) with single keystrokes. k9s reads from the local kubeconfig and points to a single cluster at a time.

k9s is not deployed to the cluster; it is installed locally by each engineer. The platform requires named kubeconfigs per cluster to avoid operating commands against the wrong cluster, a discipline carried from a prior incident. k9s respects the current kubeconfig context, so using explicit context names rather than relying on the default context prevents accidental cross-cluster commands.

---

### Karpenter

[Official docs](https://karpenter.sh/docs/) | [ADR-5](./ARCHITECTURE.md#adr-5-node-autoscaling) | [ADR-11](./ARCHITECTURE.md#adr-11-karpenter-operating-model-self-managed-vs-eks-auto-mode)

Karpenter is a pod-driven node autoscaler for Kubernetes on AWS. Unlike the Cluster Autoscaler, which scales pre-defined Auto Scaling Groups, Karpenter calls the EC2 API directly to provision instances sized to the specific resource requests of pending pods. It reads a `NodePool` CRD that declares instance family preferences, capacity type (On-Demand or Spot), AZ spread, and eviction policies, then matches each pending pod's requirements to the cheapest eligible instance type. Provisioning a new node takes 45-60 seconds from pod-pending to node-ready, versus 3-4 minutes with the Cluster Autoscaler. Karpenter also consolidates underutilized nodes through bin-packing, evicting pods to free machines when demand drops.

This platform uses three node pools with distinct capacity strategies. The `system` pool runs On-Demand instances and hosts ArgoCD, cluster controllers, CoreDNS, and the Karpenter controller itself (controllers should not run on interruptible Spot capacity). The `stateful` pool runs On-Demand instances for LGTM ingesters and compactors: evicting an ingester on a Spot interruption risks losing recently written, unflushed data blocks. The `elastic` pool uses Spot instances with an On-Demand fallback for stateless, restart-tolerant components (OTel gateway, Mimir/Loki/Tempo queriers and distributors). Ingesters carry PodDisruptionBudgets and graceful-shutdown configuration so that if a node is drained (for consolidation or an update), the ingester flushes its in-memory data to S3 before terminating.

Karpenter's interruption handler watches an SQS queue for EC2 Spot interruption notices and instance health events, published by EventBridge. When a notice arrives, Karpenter cordons and drains the affected node ahead of the two-minute Spot termination window, giving pods time for graceful shutdown. The AWS-side plumbing for this (the SQS queue, EventBridge rules, Karpenter IAM role, and node instance profile) lives in `terraform/modules/eks/karpenter.tf`. The Karpenter Helm chart and NodePool/EC2NodeClass CRDs are managed by ArgoCD.

| Criterion | Karpenter (self-managed) | Cluster Autoscaler | EKS Auto Mode |
|-----------|--------------------------|--------------------|----------------|
| Provisioning path | Direct EC2 API | Auto Scaling Groups | Managed Karpenter |
| Scale-up time | ~45-60s | ~3-4 min | ~45-60s |
| Instance flexibility | Picks per pending pod | Fixed per node group | AWS-selected |
| Spot consolidation | Strong (bin-packing) | Basic | Built-in |
| Operational weight | Operate controller, IAM, SQS | Operate ASGs | AWS operates all |
| Node OS | Any AMI | Any AMI | Bottlerocket only |
| Cost | EC2 only | EC2 only | EC2 + ~12% fee |

---

### metrics-server

[GitHub](https://github.com/kubernetes-sigs/metrics-server)

metrics-server is the Kubernetes resource metrics API implementation. It scrapes `kubelet` for CPU and memory usage from each node and exposes an aggregated API at `metrics.k8s.io`. The `kubectl top pods` and `kubectl top nodes` commands read from this API, as does the Horizontal Pod Autoscaler (HPA). Without metrics-server, HPA rules referencing `cpu` or `memory` resource metrics have no data to act on.

metrics-server is deployed via ArgoCD to `kube-system`. No extra Helm values are needed on EKS since kubelet's serving certificates are signed by the cluster CA, and the chart defaults cover EKS correctly.

---

## 5. Networking

### AWS Load Balancer Controller

[Official docs](https://kubernetes-sigs.github.io/aws-load-balancer-controller/) | [ADR-3](./ARCHITECTURE.md#adr-3-ingress-and-gateway)

The AWS Load Balancer Controller is a Kubernetes controller that translates Ingress and Service resources into AWS ALBs and NLBs. When an Ingress resource is created, the controller reads its annotations and provisions an ALB with the corresponding listeners, target groups, and certificate ARNs directly through the AWS API. When a Service of type `LoadBalancer` is created, it provisions an NLB. The controller manages the AWS resources' lifecycle alongside the Kubernetes resources, so deleting the Ingress deletes the ALB. TLS termination at the ALB uses ACM certificates, which auto-renew with zero operational intervention.

On this platform, Grafana and Headlamp sit behind an internal (non-public) ALB with an ACM certificate and SSO enforcement. The OTel ingest gateway sits behind a private NLB that backs the PrivateLink endpoint service (see the PrivateLink section). Using AWS-managed load balancers instead of an in-cluster proxy (Traefik, NGINX, Envoy) reduces operational weight: the data plane is owned by AWS, there is no controller scaling concern for in-cluster proxies, and TLS is handled by ACM.

The community ingress-nginx controller reached end-of-life in March 2026, with no further security patches. This eliminated it from consideration. Kong would bring full API-gateway capabilities (rate limiting, auth plugins, developer portal), but this platform's ingest endpoint is private and does not need API management features: the tenant isolation happens at the OTel gateway level, not at the HTTP layer. Envoy Gateway, implementing the Kubernetes Gateway API spec, is the recommended evolution path if in-cluster L7 routing needs grow significantly.

| Criterion | AWS LB Controller | Kong | Traefik | Envoy Gateway |
|-----------|--------------------|------|---------|---------------|
| Data plane | AWS ALB/NLB (managed) | In-cluster NGINX | In-cluster Go proxy | In-cluster Envoy |
| AWS integration | Native (ACM, WAF, target groups) | Needs LB in front | Needs LB in front | Needs LB in front |
| Operational weight | Low | High (config store, plugins) | Medium | Medium |
| API management | None | Full | Moderate | Routing-focused |
| ingress-nginx parity | Full for basic rules | Via plugin | Yes | Yes (Gateway API) |

---

### ExternalDNS

[GitHub](https://github.com/kubernetes-sigs/external-dns) | [AWS Route53 provider](https://github.com/kubernetes-sigs/external-dns/blob/master/docs/tutorials/aws.md)

ExternalDNS is a Kubernetes controller that watches Ingress and Service resources and creates or updates DNS records in Route53 to match. When the AWS Load Balancer Controller creates an ALB for Grafana, ExternalDNS reads the ALB hostname from the Ingress status and creates a Route53 CNAME or alias record under the platform's private hosted zone (`obs.internal`). This makes platform services reachable by name inside the VPC without manual DNS management. ExternalDNS uses an IRSA role scoped to the specific Route53 hosted zone ID, so it can only modify records in the platform's zone.

ExternalDNS pairs with cert-manager in this platform. ExternalDNS handles the DNS record for a service's hostname; cert-manager issues the TLS certificate for that hostname via a DNS-01 challenge against the same Route53 zone. Both controllers share the same zone and coordinate through Kubernetes Ingress annotations.

---

### cert-manager

[Official docs](https://cert-manager.io/docs/) | [ADR-4](./ARCHITECTURE.md#adr-4-certificates)

cert-manager is a Kubernetes-native X.509 certificate controller. It watches `Certificate` and `ClusterIssuer` resources and automates the full certificate lifecycle: requesting, validating domain ownership, issuing, and renewing. For Let's Encrypt certificates using the DNS-01 challenge, cert-manager calls the Route53 API to create a temporary `_acme-challenge` TXT record, waits for Let's Encrypt to validate it, and stores the resulting certificate as a Kubernetes Secret that can be referenced by Ingress resources or mounted into pods. This works for wildcard certificates (e.g., `*.obs.internal`) and for internal hostnames that are not resolvable from the public internet, which is the primary use case here.

The platform uses a hybrid TLS model. ACM handles TLS at the ALB edge for Grafana and Headlamp because ACM certificates auto-renew with zero operational cost and integrate directly with the AWS Load Balancer Controller. cert-manager handles everything inside the cluster: internal service certificates, the wildcard certificate for `*.obs.internal`, and any future mTLS between LGTM components. ACM certificates are non-exportable and AWS-bound; they cannot be mounted into pods or used for in-cluster mTLS. cert-manager certificates are Kubernetes Secrets, which are portable and mountable anywhere in the cluster.

cert-manager needs an IRSA role with permissions to create and delete Route53 records in the platform's hosted zone. This role is provisioned in `terraform/modules/dns/` alongside the ExternalDNS role. The two controllers share the zone but do not share the IAM role.

| Criterion | cert-manager + Let's Encrypt | ACM at ALB |
|-----------|------------------------------|------------|
| Termination point | Anywhere (ALB, pod-mounted, in-cluster) | ALB/NLB/CloudFront only |
| Renewal | Automated by cert-manager controller | Automated by AWS |
| Portability | High (cert is a K8s Secret) | Low (non-exportable, AWS-bound) |
| Wildcard / internal hostnames | Yes via DNS-01 | Public DNS only; private CA needs ACM PCA |
| mTLS / pod-mounted | Yes | No |
| Operational weight | Controller to operate, IAM role | Near zero |

---

### AWS PrivateLink

[Official docs](https://docs.aws.amazon.com/vpc/latest/privatelink/what-is-privatelink.html) | [ADR-9](./ARCHITECTURE.md#adr-9-private-network-access)

AWS PrivateLink connects services between AWS accounts over the AWS internal network without VPC peering, Transit Gateway, or any traffic traversing the public internet. An account hosting a service creates a VPC endpoint service backed by a Network Load Balancer. Consumer accounts create interface VPC endpoints that resolve to private IP addresses in their own subnets, backed by the endpoint service. DNS resolves the service's hostname to the private endpoint IP, so the application code points to a private address and never touches the internet. Access is controlled per-consumer at the endpoint service level.

On this platform, the OTLP ingest NLB (provisioned by the AWS Load Balancer Controller from the OTel gateway Service) is exposed as a PrivateLink endpoint service. Each monitored product account creates one interface endpoint pointing at this service. This gives every source account a private ingest path with no CIDR overlap issues (PrivateLink does not require VPC CIDR ranges to be non-overlapping), no VPC peering mesh to maintain, and per-consumer access revocation at the endpoint service level. The monitoring platform's VPC never exposes a public endpoint for telemetry ingest.

VPC peering was considered and rejected because CIDR overlap becomes an operational problem as the number of product accounts grows. Transit Gateway was rejected as overkill for a single service exposure: TGW is the right fit when many accounts need broad multi-service connectivity, not when the use case is one private ingest endpoint. The PrivateLink endpoint service resource is a known gap in the current Terraform (it depends on the NLB ARN, which is only available after ArgoCD syncs the OTel gateway Service) and will be added in a follow-up.

| Criterion | PrivateLink | VPC Peering | Transit Gateway |
|-----------|-------------|-------------|-----------------|
| CIDR overlap | Not required | Must not overlap | Not required |
| Scale | Per-service endpoint | N accounts = N peering connections | Shared hub for all traffic |
| Access control | Per-consumer allow/deny | Route tables, security groups | Route tables, attachment policies |
| Setup complexity | One endpoint service + per-account endpoint | One peering connection per pair | TGW + attachments + route tables |
| Best for | Exposing one service to many accounts | Few accounts, simple setup | Broad multi-service connectivity |

---

## 6. Security and Identity

### EKS Access Entries and IAM Identity Center

[Access entries docs](https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html) | [IAM Identity Center docs](https://docs.aws.amazon.com/singlesignon/latest/userguide/what-is.html) | [ADR-6](./ARCHITECTURE.md#adr-6-cluster-access)

EKS Access Entries is the API-native mechanism for granting Kubernetes RBAC permissions to IAM principals. An administrator creates an `aws_eks_access_entry` resource mapping a principal ARN (IAM user, role, or group) to an access policy (a curated set of Kubernetes permissions) and optionally to a Kubernetes group. The cluster evaluates access entries through the EKS API rather than through the `aws-auth` ConfigMap. This eliminates the `aws-auth` lockout risk: a bad edit to the ConfigMap can remove the last admin from the cluster, making recovery impossible without out-of-band AWS support. With access entries, the AWS API is always the source of truth, and a misconfigured entry just fails to grant access; it cannot revoke other principals' access.

IAM Identity Center (formerly AWS SSO) provides centralized identity for human access. Engineers authenticate through the corporate IdP, receive a short-lived IAM role for their permission set (admin, engineer, or viewer), and use that role ARN to authenticate to both the AWS CLI and the EKS cluster. The access entry uses the IAM Identity Center role ARN as the principal, so adding or removing a team member's cluster access is a change to their Identity Center assignment, audited through AWS CloudTrail. There is no `kubeconfig` generation ceremony; engineers assume the role through the AWS CLI or the Identity Center portal and run `aws eks update-kubeconfig`.

The platform defines three access tiers managed in `terraform/modules/k8s-access/`: `admin` (full cluster admin, restricted to platform engineers), `engineer` (namespace-scoped read and limited write, for application engineers), and `viewer` (read-only, for SRE observability review). Access changes go through an Atlantis PR, which keeps access modifications peer-reviewed and auditable in Git.

| Criterion | EKS Access Entries (API mode) | aws-auth ConfigMap |
|-----------|-------------------------------|---------------------|
| Management | AWS API, Terraform-native | Edit a Kubernetes ConfigMap manually |
| Lockout risk | No: a bad entry fails to grant, does not revoke | Yes: a bad edit can lock out all admins |
| IAM Identity Center support | Directly maps SSO role ARNs | Manual ARN mapping, error-prone |
| Auditability | CloudTrail + Terraform state | ConfigMap edit history only |
| New cluster recommendation | Yes | Legacy only |

---

### IRSA (IAM Roles for Service Accounts)

[Official docs](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html) | [ADR-10](./ARCHITECTURE.md#adr-10-in-cluster-aws-authentication-pod-identity-vs-irsa)

IRSA (IAM Roles for Service Accounts) is the established mechanism for granting Kubernetes pods permission to call AWS APIs without static credentials. It works by associating an OIDC identity provider (backed by the EKS cluster's OIDC issuer URL) with IAM. A Kubernetes ServiceAccount is annotated with an IAM role ARN; the pod assumes that role by exchanging a Kubernetes-issued token for temporary AWS credentials via the OIDC provider. The IAM role's trust policy validates the token's issuer URL, audience, and subject (the namespace and ServiceAccount name), ensuring that only the specific pod's ServiceAccount can assume the role.

On this platform, IRSA is the current standard for all in-cluster AWS access. Each LGTM component (Mimir, Loki, Tempo, Grafana) has a dedicated IRSA role scoped to its specific S3 bucket and prefix: Mimir's role allows only `s3:*` on `obs-mimir-*`, not on the Loki or Tempo buckets. This least-privilege structure means a compromise of one component's credentials cannot access other components' data. Roles are defined in `terraform/modules/data/` (S3 access) and `terraform/modules/eks/iam.tf` (controller roles for the LB controller, ExternalDNS, cert-manager, ESO).

IRSA's key operational limitation is that each IAM role's trust policy embeds the cluster's OIDC issuer URL. For a production clone of this platform in a separate AWS account, every IRSA role must be updated with the new cluster's OIDC URL. This is manageable at small scale but becomes tedious with many clusters. EKS Pod Identity (ADR-10) solves this with a cluster-agnostic trust model.

---

### EKS Pod Identity

[Official docs](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html) | [ADR-10](./ARCHITECTURE.md#adr-10-in-cluster-aws-authentication-pod-identity-vs-irsa)

EKS Pod Identity is the newer alternative to IRSA, generally available since November 2023 and AWS's recommended default for new workloads as of 2026. Instead of encoding the cluster's OIDC issuer URL in the IAM role trust policy, Pod Identity uses an `aws_eks_pod_identity_association` resource that maps an IAM role to a specific namespace and ServiceAccount name within a specific cluster. The IAM role's trust policy contains no cluster-specific information; the association is the binding. This means one IAM role can be reused across multiple clusters by creating one association per cluster, with no IAM changes required when adding a new cluster.

Pod Identity requires the EKS Pod Identity Agent add-on, which runs as a DaemonSet on every node and serves the credential-vending API to pods on that node. When a pod's ServiceAccount has a Pod Identity association, the agent intercepts the pod's credential request and returns temporary AWS credentials for the mapped role. From the application's perspective, the AWS SDK call pattern is identical to IRSA; only the infrastructure configuration changes. Pod Identity is not supported on Fargate pods, which continue to use IRSA.

ADR-10 targets Pod Identity as the default for new in-cluster workloads. Migrating an existing IRSA component means: enabling the Pod Identity Agent add-on, creating an `aws_eks_pod_identity_association` for the component, removing the OIDC trust statement from the IAM role, and removing the ServiceAccount annotation. The IRSA OIDC provider stays in place for any component that still needs it (Fargate pods, or chart versions without Pod Identity support).

| Criterion | IRSA | EKS Pod Identity |
|-----------|------|------------------|
| Trust mechanism | OIDC provider per cluster; URL baked into role trust | Association resource per cluster; role has no cluster-specific trust |
| Cross-cluster reuse | N clusters = N trust statements per role | One role, one association per cluster |
| Cluster prerequisite | OIDC provider (created with the cluster) | Pod Identity Agent add-on (DaemonSet) |
| Fargate support | Yes | No |
| Maturity | Battle-tested since 2019 | GA Nov 2023; AWS-recommended default in 2026 |

---

### External Secrets Operator (ESO)

[Official docs](https://external-secrets.io/latest/) | [AWS Secrets Manager provider](https://external-secrets.io/latest/provider/aws-secrets-manager/)

External Secrets Operator is a Kubernetes operator that reads secrets from external providers (AWS Secrets Manager, SSM Parameter Store, HashiCorp Vault, and others) and writes them as Kubernetes Secret resources. Engineers define an `ExternalSecret` resource specifying the provider path and the target Kubernetes Secret name; ESO reconciles the value from the provider into the cluster at a configurable refresh interval. No plaintext secret values appear in Git. The operator's own AWS access uses an IRSA role, so there is no static credential for ESO itself.

On this platform, ESO replaces any manual credential management step for the LGTM stack. The Grafana Aurora database master credential is stored in Secrets Manager by Aurora's managed secret feature and synced into the cluster by ESO, where Grafana reads it as a standard Kubernetes Secret. OIDC client secrets, Slack and PagerDuty tokens, and any third-party credentials that ArgoCD-managed components need follow the same pattern: stored in Secrets Manager under the `obs/` prefix, synced into the cluster by ESO, consumed by pods. Terraform's IRSA role for ESO is scoped to the Aurora master secret ARN and the `obs/*` path in Secrets Manager.

---

## 7. Infrastructure

### Terraform

[Official docs](https://developer.hashicorp.com/terraform/docs) | [ADR-8](./ARCHITECTURE.md#adr-8-infrastructure-as-code) | [ADR-12](./ARCHITECTURE.md#adr-12-terraform-delivery-atlantis)

Terraform is the IaC tool for all AWS-side resources on this platform. It provisions the VPC, EKS cluster, IAM roles, S3 buckets, Aurora, Route53 zones, and the Karpenter interruption infrastructure. The key architectural boundary is: Terraform owns AWS resources; ArgoCD owns everything running inside the cluster. This boundary prevents the two tools from managing the same object (which leads to drift and ordering conflicts) and makes each layer independently auditable. No `helm_release` resources exist in Terraform; Helm charts are ArgoCD's domain.

The platform's Terraform is organized into five modules by blast radius. `network` is the longest-lived and most stable layer: the VPC, subnets, routing tables, NAT gateways, and VPC endpoints survive any cluster rebuild and must not be touched by cluster-level changes. `eks` owns the replaceable compute layer: the control plane, IAM/OIDC, core add-ons, bootstrap node group, and Karpenter AWS plumbing. `data` holds the state that must outlive the cluster: S3 buckets, lifecycle policies, IRSA roles, and Aurora. `dns` owns the private hosted zone and the DNS-related IRSA roles. `k8s-access` owns Access Entries and is kept separate because access changes are frequent, small, and security-sensitive; isolating them makes their plans trivially small and reviewable. Each module has its own Terraform state key, so a `terraform plan` on one module does not lock another.

State is stored in an S3 backend with native S3 locking (`use_lockfile = true`, requires Terraform >= 1.11). This removes the need for a DynamoDB lock table entirely. One state file per environment; environment directories under `terraform/environments/` call the shared modules and set the environment-specific values in `terraform.tfvars`. Terraform auto-loads `terraform.tfvars`, so no custom Atlantis workflow with a `-var-file` flag is needed. The AWS provider's `default_tags` block applies `Project`, `Environment`, and `ManagedBy` tags to all resources, making module-level tag-merge locals redundant.

| Layer | Module | What it owns | Why separate |
|-------|--------|-------------|--------------|
| Network | `network` | VPC, subnets, NAT, endpoints | Longest-lived; cluster rebuilds must not touch it |
| Compute | `eks` | Cluster, IAM, add-ons, bootstrap node group, Karpenter plumbing | Replaceable; destroy/recreate independently |
| State | `data` | S3 buckets, IRSA, Aurora | Outlives the cluster; guarded from compute changes |
| DNS | `dns` | Private zone, DNS-scoped IRSA | Shared across cluster and future spokes |
| Access | `k8s-access` | EKS Access Entries | Frequent, small, security-sensitive changes |

---

## 8. Data Layer

### Amazon S3 (signal storage)

[Official docs](https://docs.aws.amazon.com/s3/) | [S3 gateway endpoint](https://docs.aws.amazon.com/vpc/latest/privatelink/vpc-endpoints-s3.html)

Amazon S3 is the storage backend for all telemetry signal data on this platform. Mimir, Loki, and Tempo all write their block data to S3 buckets and read from S3 for queries beyond the ingester's in-memory window. This design means the LGTM stack itself is stateless: ingesters hold a short in-memory window and flush to S3; queriers read from S3 for historical data; there are no long-lived volumes attached to any LGTM pod. A pod restart or node replacement does not lose data as long as the ingester flushed its current block before terminating. S3's object durability (11 nines) and independent lifecycle from the EKS cluster make it the correct storage tier for persistent telemetry data.

Each signal type uses a dedicated bucket: `obs-mimir-blocks-<env>` (metrics), `obs-loki-chunks-<env>` (logs), `obs-tempo-traces-<env>` (traces), and `obs-mimir-ruler-<env>` (recording/alert rules). Lifecycle policies transition objects to S3 Infrequent Access after 30 days for metrics (query frequency drops steeply beyond recent data) and expire objects at the per-tenant retention limit. All buckets have versioning enabled, public access blocked, and SSE-KMS encryption. Each component's IRSA role permits access only to its own bucket, enforcing least-privilege at the IAM level.

An S3 gateway VPC endpoint in `terraform/modules/network/endpoints.tf` routes all S3 traffic through the AWS backbone rather than the NAT gateway. This keeps LGTM data traffic private and eliminates NAT bandwidth costs for S3 reads and writes, which are the dominant traffic pattern for the query and compaction paths.

---

### Aurora Serverless v2 (Grafana state)

[Official docs](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-serverless-v2.html) | [Secrets Manager integration](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/rds-secrets-manager.html)

Aurora Serverless v2 is a Postgres-compatible managed database that scales its compute capacity in fine-grained Aurora Capacity Units (ACUs) between a minimum and maximum, pausing when idle and scaling up in response to load. This platform uses Aurora Serverless v2 for Grafana's state database (dashboards, datasources, user preferences, alert history, API keys). The resource is defined in `terraform/modules/data/grafana-db.tf` and configured with `min_capacity = 0.5`, `max_capacity = 4`, and `backup_retention_period = 7` days. Aurora handles automated backups and point-in-time recovery without any cluster-side snapshot management.

Aurora was chosen for Grafana's database over an in-cluster Postgres PVC for three concrete reasons. First, Grafana reads its admin password only during first initialization; if Grafana restarts and finds an existing database with credentials already set, it does not re-read the credential. A PVC survives a pod restart but not a cluster rebuild. An Aurora cluster is completely independent of the EKS lifecycle, so rebuilding the cluster leaves Grafana's state intact and accessible. Second, a two-replica Grafana deployment (required for HA) needs a volume with `ReadWriteMany` access mode. AWS EBS volumes are `ReadWriteOnce` and cannot be mounted by two pods at the same time. Aurora serves both replicas simultaneously. Third, Aurora's managed backup and point-in-time recovery covers DR automatically; EBS-backed Postgres in Kubernetes requires explicit snapshot scheduling and recovery runbooks.

Aurora's master credential is automatically stored in AWS Secrets Manager through the managed master user secret feature. ESO syncs this secret into the cluster as a Kubernetes Secret, which Grafana reads through a standard environment variable reference. The credential never appears in Git or in any Terraform state output.

---

### SQS and EventBridge (Karpenter interruption)

[EC2 Spot interruption notices](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/spot-instance-termination-notices.html)

Amazon EventBridge and SQS provide the interruption handling path for Karpenter's Spot instance management. AWS publishes EC2 lifecycle events (Spot interruption notices, instance rebalance recommendations, scheduled maintenance events, and instance health state changes) as EventBridge events. Karpenter subscribes to these events through an SQS queue: EventBridge rules forward the relevant event types to the queue, and the Karpenter controller polls the queue to detect upcoming node terminations. When a Spot interruption notice arrives (two minutes before AWS reclaims the instance), Karpenter cordons and drains the affected node, triggering graceful pod shutdown and rescheduling before the termination occurs.

Without this interruption handler, Spot terminations appear to the cluster as sudden node failures with no warning. Pods get a brief `SIGTERM` from the kubelet but the node itself disappears within two minutes, which is not enough time for all pods to flush state and terminate cleanly. The SQS-based handler gives Karpenter advance notice so it can orchestrate the drain proactively. The SQS queue, EventBridge rules, and the Karpenter IAM role permission to consume from the queue are all provisioned in `terraform/modules/eks/karpenter.tf`.
