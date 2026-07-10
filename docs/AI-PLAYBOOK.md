# AI Agent Playbook

Defined agent workflows for common tasks in this repository. Each playbook specifies the task, the context the agent needs, the expected output, and the validation steps. Use these as prompts or as instructions when spawning an AI sub-agent.

---

## How to use this playbook

Each playbook is a self-contained brief. Copy the **Agent prompt** block and use it as the starting prompt for Claude Code, a sub-agent, or any AI coding assistant working in this repo. The **Validation** section lists what to check before merging.

All agents must follow `AGENTS.md` and `writting-style.md`. If the agent produces documentation, it must use active voice, no em dashes, and reference evidence from the codebase.

---

## 1. Terraform module change review

**When to use:** before opening an Atlantis PR for any Terraform change. Run this after writing the change, before committing.

**Agent prompt:**
```
Review the Terraform changes in [MODULE PATH] for this platform.

Context:
- This repo manages a central LGTM observability platform on EKS.
- Module blast-radius layers: network > eks > data > dns > k8s-access.
- The AWS provider default_tags applies Project, Environment, ManagedBy to all resources. Do not flag missing tags.
- account_id = "000000000000" and REPLACE are intentional placeholders, not errors.
- No helm_release resources belong in Terraform. No aws-auth ConfigMap patterns.
- IRSA roles must be scoped to a single component's resources (one bucket, one secret ARN).

Review for:
1. Blast-radius correctness: is this change in the right module?
2. Variable hygiene: are new variables necessary, or does a local constant or provider default cover it?
3. IRSA scoping: does any role grant access beyond its component's resources?
4. Placeholder compliance: no real account IDs or ARNs committed.
5. Tag logic: no tag-merge locals that duplicate default_tags.
6. Unused outputs or variables.

Output one line per finding in the format:
  file.tf:L<N>: <tag>: <what>. <fix>.
Tags: delete / shrink / yagni / native / security.
End with: net: -N lines possible. or Clean.
```

**Validation after review:**
```bash
terraform -chdir=terraform/environments/nonproduction validate
terraform -chdir=terraform/environments/nonproduction fmt -check
```

---

## 2. New ArgoCD application onboarding

**When to use:** adding a new component or add-on to the platform via ArgoCD.

**Agent prompt:**
```
Generate an ArgoCD Application manifest and, if needed, a Helm values override file for a new component on this platform.

Component details:
- Name: [COMPONENT NAME]
- Helm chart repo URL: [CHART REPO URL]
- Chart name: [CHART NAME]
- Chart version: [VERSION]
- Target namespace: [NAMESPACE]
- Environment: nonproduction
- Does it need AWS access (IRSA)? [YES/NO; if yes, describe what it accesses]
- Does it need secrets from Secrets Manager? [YES/NO; if yes, list the secret paths]

Rules:
- Output the Application manifest at gitops/apps/nonproduction/<name>.yaml.
- Use destination.name: obs-nonprod (never server: https://kubernetes.default.svc).
- Set syncPolicy.automated with prune: true and selfHeal: true.
- Set syncOptions: [CreateNamespace=true, ServerSideApply=true].
- Only include valuesObject entries that differ from the chart's documented defaults.
- If it needs AWS access, output the IRSA Terraform resource stub for terraform/modules/eks/irsa-addons.tf.
- If it needs secrets, output an ExternalSecret manifest with the correct Secrets Manager path reference.
- Follow gitops/apps/nonproduction/karpenter.yaml as the format reference.
```

**Validation:**
- Confirm `targetRevision` exists in the chart repository's published releases.
- Confirm no chart-default values appear in the `valuesObject`.
- Confirm `destination.name` is set.
- If IRSA is added, run `terraform validate` in the `eks` module.

---

## 3. Access entry change

**When to use:** adding or modifying a human's cluster access (new engineer, role change, offboarding).

**Agent prompt:**
```
Generate the Terraform change for a cluster access modification in terraform/modules/k8s-access/.

Request:
- Action: [ADD / MODIFY / REMOVE]
- Principal: [IAM Identity Center role ARN, format: arn:aws:iam::000000000000:role/AWSReservedSSO_<permission-set>_<id>]
- Access tier: [admin / engineer / viewer]
- Environment: [nonproduction / production / both]

Rules:
- The cluster uses EKS Access Entries in API mode. No aws-auth ConfigMap.
- admin maps to the AmazonEKSClusterAdminPolicy access policy.
- engineer maps to the AmazonEKSEditPolicy access policy, namespace-scoped if applicable.
- viewer maps to the AmazonEKSViewPolicy access policy.
- Keep the principal ARN as a placeholder if the real ARN is not provided; use REPLACE.
- Match the existing resource naming pattern in terraform/modules/k8s-access/main.tf.
- One aws_eks_access_entry + one aws_eks_access_policy_association per principal per environment.

Output only the HCL diff, no surrounding boilerplate, no explanatory prose.
```

**Validation:**
```bash
terraform -chdir=terraform/environments/nonproduction validate
```
Confirm the plan shows only `aws_eks_access_entry` and `aws_eks_access_policy_association` resources.

---

## 4. Architecture Decision Record (ADR)

**When to use:** recording a new tool selection or design decision that affects the platform.

**Agent prompt:**
```
Write a new Architecture Decision Record for docs/ARCHITECTURE.md following the existing ADR format.

Decision topic: [TOPIC]
Options considered: [LIST THE OPTIONS]
Recommendation: [CHOSEN OPTION AND WHY]
Context: [WHAT PROBLEM THIS SOLVES AND WHY IT MATTERS NOW]

Format rules:
- Use the same structure as existing ADRs in docs/ARCHITECTURE.md: Context, comparison table, Recommendation, Consequences, Sources.
- Comparison table must have at least three columns (Criterion, Option A, Option B).
- Recommendation paragraph must state the chosen option, the primary reason, and the condition under which the alternative becomes relevant.
- Consequences paragraph covers what changes in the repo and what the operational commitment is.
- Sources section lists at least two external references as markdown links.
- Follow writting-style.md: active voice, no em dashes, no buzzwords, US English.
- Do not add the ADR number; that is assigned by the reviewer.
```

**Validation:**
- Cross-check that the recommendation aligns with existing ADRs (no contradiction with ADR-1 through ADR-12).
- Confirm the Sources links are real, accessible URLs.
- Confirm no em dashes appear in the text.

---

## 5. OTLP source onboarding guide

**When to use:** generating a step-by-step guide for a product team setting up telemetry export to the platform from their AWS account.

**Agent prompt:**
```
Generate a source account onboarding guide for a team sending telemetry to the central observability platform.

Source account details:
- Runtime: [ECS Fargate / ECS on EC2 / bare EC2 / other EKS cluster]
- AWS account ID: 000000000000 (placeholder)
- Signals to send: [metrics / logs / traces; list all that apply]
- Existing log setup: [Elasticsearch / CloudWatch / none]

Platform details:
- Ingest path: PrivateLink endpoint (NLB-backed, private DNS)
- Auth: IAM sigv4 via task/instance role + ADOT
- Tenant: derived from service.namespace + deployment.environment resource attributes
- Required attributes: service.name, service.namespace, deployment.environment, trace_id (if tracing)

Output:
1. IAM policy the source account needs for the task/instance role (least-privilege, sigv4 signing only).
2. PrivateLink interface endpoint Terraform stub for the source account's VPC.
3. ADOT collector config for the runtime (ECS task definition snippet or EC2 systemd unit).
4. OTel SDK resource attribute setup (language-agnostic pseudocode).
5. Validation steps: how to confirm telemetry is arriving and attributed to the correct tenant.

Follow writting-style.md for all prose. No em dashes. Cite the correct ADOT documentation URL.
```

**Validation:**
- Confirm the IAM policy uses `sts:AssumeRole` or direct sigv4 signing only, not `s3:*` or broader policies.
- Confirm `service.namespace` and `deployment.environment` are set in the ADOT config's resource attributes.
- Confirm the PrivateLink endpoint stub uses the placeholder account ID `000000000000`.

---

## 6. LGTM component version upgrade

**When to use:** bumping the Helm chart version for Mimir, Loki, Tempo, or Grafana.

**Agent prompt:**
```
Upgrade the Helm chart version for [COMPONENT] on this platform.

Component: [mimir / loki / tempo / grafana]
Current version: [CURRENT targetRevision in gitops/apps/nonproduction/<component>.yaml]
Target version: [TARGET VERSION]

Files to update:
- gitops/apps/nonproduction/<component>.yaml: update targetRevision
- gitops/values/nonproduction/<component>.yaml: check for any deprecated or renamed values

Steps:
1. Read the component's changelog between the current and target versions.
2. Identify any breaking changes in values schema (renamed keys, removed options, new required fields).
3. Update targetRevision in the Application manifest.
4. Update any values in gitops/values/nonproduction/<component>.yaml that changed in the new version.
5. Flag any CRD changes that require a pre-upgrade step (Mimir and Tempo occasionally add CRDs).

Output:
- The updated Application manifest diff.
- The updated values file diff (if any values changed).
- A bullet list of breaking changes from the changelog that require operator action before or after the upgrade.
- A note if CRDs must be applied manually before ArgoCD syncs the chart.

Do not change any value that is not affected by the version bump.
```

**Validation:**
- Confirm the new `targetRevision` exists in the chart repository's published releases.
- Confirm any CRD changes are documented in the output and flagged for operator action.
- Run a `helm template` dry-run locally if chart access is available.

---

## 7. PrivateLink consumer setup

**When to use:** generating the infrastructure for a product account to connect to the platform's OTLP ingest endpoint.

**Agent prompt:**
```
Generate the Terraform configuration for a product AWS account to connect to the central observability platform's PrivateLink endpoint service.

Product account: 000000000000 (placeholder)
Platform account: 000000000000 (placeholder)
Product account VPC ID: REPLACE
Product account private subnet IDs: [REPLACE, REPLACE, REPLACE]
Endpoint service name: REPLACE (provided by the platform team after the endpoint service is created)
Region: REPLACE

Output:
- aws_vpc_endpoint resource for the interface endpoint in the product account.
- aws_security_group resource allowing outbound on port 4317 (OTLP gRPC) and 4318 (OTLP HTTP) to the endpoint.
- aws_route53_record or private DNS note if private DNS is not enabled on the endpoint.
- One output: the endpoint's private DNS name, for use in the ADOT collector config.

Use placeholder values throughout. The platform's endpoint service name is REPLACE until the NLB exists.
Follow the placeholder convention: 000000000000 for account IDs, REPLACE for resource identifiers.
```

**Validation:**
- Confirm `vpc_endpoint_type = "Interface"`.
- Confirm the security group allows egress only on ports 4317 and 4318.
- Confirm no real ARNs or account IDs appear in the output.

---

## 8. Cost attribution query

**When to use:** investigating per-tenant cost or S3 storage growth, or preparing a FinOps report.

**Agent prompt:**
```
Analyze the cost structure of the central observability platform and produce a FinOps summary.

Reference docs/FINOPS.md for the cost model and tagging strategy.

Investigate:
1. Which S3 buckets hold the most data and which lifecycle tier they are in (standard vs IA).
   Buckets: obs-mimir-blocks-<env>, obs-loki-chunks-<env>, obs-tempo-traces-<env>.
2. Which Karpenter node pool (system, stateful, elastic) accounts for the most EC2 spend.
   The elastic pool uses Spot; the system and stateful pools use On-Demand.
3. NAT gateway costs: the S3 gateway endpoint keeps S3 traffic off NAT. Confirm it is in place in terraform/modules/network/endpoints.tf.
4. Aurora ACU usage pattern for the Grafana DB (min 0.5, max 4 ACUs).

Output:
- A bullet list of the top cost drivers, ordered by estimated impact.
- For each driver, the Terraform resource or GitOps value that controls it.
- For each driver, the configuration knob available to reduce cost (lower retention, smaller ACU ceiling, Spot expansion).
- Flag any missing cost controls (e.g., no per-tenant retention override set, no Mimir compaction configured).
```

**Validation:**
- Cross-reference findings against `docs/FINOPS.md`.
- Confirm the S3 gateway endpoint exists in `terraform/modules/network/endpoints.tf`.
- Confirm Karpenter elastic pool uses Spot (`spec.disruption.consolidationPolicy` and `spec.template.spec.requirements.on-demand` weight).

---

## Agent model recommendations

| Task | Recommended model | Why |
|------|-------------------|-----|
| Terraform review (#1) | claude-sonnet-4-6 | Code analysis, HCL pattern matching |
| GitOps onboarding (#2) | claude-sonnet-4-6 | YAML generation with schema awareness |
| Access entry change (#3) | claude-haiku-4-5 | Narrow, structured output; low complexity |
| ADR writing (#4) | claude-opus-4-8 | Long-form reasoning, trade-off synthesis |
| OTLP onboarding guide (#5) | claude-opus-4-8 | Multi-signal, multi-runtime depth |
| Component upgrade (#6) | claude-sonnet-4-6 | Changelog analysis + diff generation |
| PrivateLink consumer setup (#7) | claude-sonnet-4-6 | Structured Terraform output |
| Cost attribution (#8) | claude-sonnet-4-6 | Cross-file analysis against FINOPS.md |

All models reference: [claude-sonnet-4-6](https://www.anthropic.com/claude), [claude-opus-4-8](https://www.anthropic.com/claude), [claude-haiku-4-5](https://www.anthropic.com/claude). Current IDs as of July 2026: `claude-sonnet-4-6`, `claude-opus-4-8`, `claude-haiku-4-5-20251001`.

---

## Project slash commands

These commands live in `.claude/commands/` and are available as `/project:<name>` in any Claude Code session opened in this repo:

| Command | File | Use when |
|---------|------|----------|
| `/project:tf-review` | `.claude/commands/tf-review.md` | Before any Atlantis PR for a Terraform change |
| `/project:app-onboard` | `.claude/commands/app-onboard.md` | Adding a new ArgoCD Application and Helm values |
| `/project:adr` | `.claude/commands/adr.md` | Writing a new Architecture Decision Record |
| `/project:access` | `.claude/commands/access.md` | Adding, changing, or removing a human's cluster access |
| `/project:otlp-onboard` | `.claude/commands/otlp-onboard.md` | Generating onboarding material for a new product account |

---

## Global skill activations

These global skills are available in Claude Code sessions and are relevant to this repo:

| Skill | Activation | Use when |
|-------|-----------|----------|
| ponytail | `/ponytail` | Any Terraform or GitOps change. Enforces YAGNI, flags over-engineering. |
| ponytail-review | `/ponytail:ponytail-review` | Before opening a PR. Finds removable lines. |
| graphify | `/graphify` | Tracing cross-file dependencies. Building or querying the knowledge graph. |

**Suggested session pattern:**
1. Activate `/ponytail` at session start for implementation work.
2. Use `/graphify query "<question>"` for architecture questions before writing code.
3. Use `/project:tf-review` or `/project:app-onboard` for the specific task at hand.
4. Run `/ponytail:ponytail-review` before committing a diff.
