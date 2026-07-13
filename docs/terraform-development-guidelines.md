# Terraform Development Guidelines

This document defines the Terraform authoring standards for the central observability platform. It covers code style, module design, state management, security, testing, and Atlantis-specific patterns. Read `AGENTS.md` for repository layout and blast-radius rules before applying anything here.

---

## 1. Core Principles

**Declarative and idempotent.** Every Terraform file describes desired state, not a sequence of operations. Running `terraform apply` ten times against an unchanged configuration must produce zero diff on the tenth run.

**Minimal blast radius.** A change to the `network` module can destroy the VPC and take down the entire cluster. A change to `k8s-access` only affects human login. Match every change to the correct layer (see §2) before writing a single line.

**Clarity over cleverness.** HCL is a configuration language read by on-call engineers at 2am. Avoid dynamic constructs that require mental execution to understand. A straightforward `for_each` over a known map is always preferable to a nested `dynamic` block when a simpler structure works.

**No speculative infrastructure.** Do not add variables, resources, or modules for scenarios that do not exist yet. Add them when the requirement is confirmed and the PR is scoped to that work.

---

## 2. Project Structure

### Repository layout

```
terraform/
  environments/
    nonproduction/
      backend.tf       # S3 backend with native locking
      main.tf          # provider block + all module calls
      variables.tf     # environment-level inputs
      output.tf        # environment-level outputs
      versions.tf      # required_version + required_providers
      terraform.tfvars # non-secret values; auto-loaded by Atlantis
    production/
      ...              # same shape; different tfvars values
  modules/
    network/           # VPC, subnets, NAT, S3/interface endpoints
    eks/               # cluster, IAM/OIDC, add-ons, Karpenter plumbing
    data/              # S3 buckets, lifecycle, IRSA roles, Aurora
    dns/               # private hosted zone, ExternalDNS/cert-manager IRSA
    k8s-access/        # EKS Access Entries per tier
```

### File naming conventions

Every module directory uses the same four standard files:

| File | Purpose |
|------|---------|
| `main.tf` | Resource definitions and data sources |
| `variables.tf` | Input variable declarations |
| `outputs.tf` | Output value declarations |
| `versions.tf` | `terraform` block with `required_version` and `required_providers` |

Split large modules by concern: `irsa.tf` for IAM roles in the `data` module, `karpenter.tf` for Karpenter resources in `eks`. Each file is named after the concern it owns, not after the resource type.

### Blast-radius layer order

Apply changes in this order when a PR spans more than one layer:

```
network > eks > data > dns > k8s-access
```

| Layer | Module | Risk if destroyed |
|-------|--------|-------------------|
| 1 - Network | `network` | Catastrophic: all cluster traffic stops |
| 2 - Compute | `eks` | High: cluster rebuild; data safe in S3/Aurora |
| 3 - State | `data` | Critical: data loss if buckets are deleted |
| 4 - DNS | `dns` | Medium: name resolution breaks |
| 5 - Access | `k8s-access` | Low: only human access is affected |

---

## 3. Naming Conventions

### Resources

Follow the pattern `<cluster_name>-<component>-<role>` for all AWS resource names. Use the `cluster_name` variable as the prefix so every resource ties back to its cluster without ambiguity.

```hcl
resource "aws_s3_bucket" "telemetry" {
  for_each = local.buckets
  bucket   = each.value  # set in locals as "${var.cluster_name}-mimir-blocks-${var.environment}"
}

resource "aws_iam_role" "eso" {
  name = "${var.cluster_name}-external-secrets"
}
```

### Variables

Use `snake_case`. Variable names describe the value, not the infrastructure construct that uses it.

- Good: `metrics_expiration_days`, `private_subnet_ids`, `enable_karpenter`
- Avoid: `metricsExp`, `subnets`, `karpenterEnabled`

### Outputs

Name outputs after what they expose, not how they were built.

- Good: `vpc_id`, `oidc_provider_arn`, `bucket_names`, `cluster_name`
- Avoid: `aws_vpc_main_id`, `module_network_output_vpc`

### Local values

Name locals after the concept they represent.

```hcl
locals {
  az_count          = 3
  azs               = slice(data.aws_availability_zones.available.names, 0, local.az_count)
  nat_gateway_count = var.single_nat_gateway ? 1 : local.az_count
}
```

---

## 4. Variables and Inputs

### Always specify the type

Every variable must have an explicit `type` constraint. `type = any` disables validation and produces confusing plan diffs.

```hcl
# Good
variable "private_subnet_ids" {
  description = "Private subnet IDs (multi-AZ). All node and control plane ENIs live here."
  type        = list(string)
}

variable "access" {
  description = "Principal ARN lists per access tier"
  type = object({
    platform_admin = list(string)
    engineer       = list(string)
    viewer         = list(string)
  })
}
```

### Always add a description

Every variable must have a `description`. Descriptions explain the business or operational context, not just the data type.

```hcl
variable "metrics_expiration_days" {
  description = "Days before Mimir blocks objects expire in S3. Production uses 365; nonproduction uses 90 to control cost."
  type        = number
  default     = 365
}
```

### Required vs optional variables

Use `default = null` for optional variables that modules should treat as disabled. Do not use `default = ""` for string optionals - an empty string and an absent value are different things.

```hcl
variable "kms_key_arn" {
  description = "KMS key ARN for S3 server-side encryption. Null uses SSE-S3 (AES256)."
  type        = string
  default     = null
}
```

Callers can then branch cleanly:

```hcl
sse_algorithm     = var.kms_key_arn == null ? "AES256" : "aws:kms"
kms_master_key_id = var.kms_key_arn
```

### Validation blocks

Add `validation` blocks for inputs with a known constraint that would otherwise only fail at apply time.

```hcl
variable "environment" {
  description = "Deployment environment"
  type        = string
  validation {
    condition     = contains(["nonproduction", "production"], var.environment)
    error_message = "environment must be one of: nonproduction, production"
  }
}

variable "retention_days" {
  description = "S3 object retention in days"
  type        = number
  validation {
    condition     = var.retention_days >= 1 && var.retention_days <= 3650
    error_message = "retention_days must be between 1 and 3650"
  }
}
```

### Values that never change

Do not create a variable for a value that is fixed by design. Use a local instead.

```hcl
# Avoid: a variable no one will ever pass a different value for
variable "replication_factor" {
  type    = number
  default = 3
}

# Correct: fixed by the LGTM stack design (NFR-2)
locals {
  az_count = 3
}
```

---

## 5. Outputs

### Expose contracts, not internals

Module outputs form a contract with the environment root. Expose only what callers need to wire modules together.

```hcl
# outputs.tf in the eks module
output "cluster_name" {
  description = "EKS cluster name (pass to k8s-access and dns modules)"
  value       = aws_eks_cluster.main.name
}

output "oidc_provider_arn" {
  description = "OIDC provider ARN (pass to data and dns modules for IRSA trust policies)"
  value       = aws_iam_openid_connect_provider.eks.arn
}

output "node_security_group_id" {
  description = "Security group ID attached to all nodes (pass to data module for Aurora ingress)"
  value       = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
}
```

### Mark sensitive outputs

Any output that contains a secret value or credential-adjacent data must carry `sensitive = true`.

```hcl
output "grafana_db_endpoint" {
  description = "Writer endpoint of the Grafana Aurora cluster"
  value       = aws_rds_cluster.grafana.endpoint
  sensitive   = true
}
```

---

## 6. Local Values

### When to use locals

Use locals for:

- Computed values reused in multiple places in the same file
- String interpolations that appear more than once
- Maps used as `for_each` inputs
- Clarifying names for complex expressions

```hcl
locals {
  cluster_full_name = "${var.cluster_name}-cluster"
  private_cidrs     = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 4, i)]
  public_cidrs      = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 8, 240 + i)]

  buckets = {
    mimir_blocks = "${var.cluster_name}-mimir-blocks-${var.environment}"
    mimir_ruler  = "${var.cluster_name}-mimir-ruler-${var.environment}"
    loki_chunks  = "${var.cluster_name}-loki-chunks-${var.environment}"
    tempo_traces = "${var.cluster_name}-tempo-traces-${var.environment}"
  }
}
```

### Tag handling: trust default_tags

The AWS provider's `default_tags` block in each environment root applies `Project`, `Environment`, and `ManagedBy` to every resource automatically. Do not reproduce these in module locals.

```hcl
# Environment root (main.tf) - correct
provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = "observability-platform"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
```

Modules set only resource-specific tags:

```hcl
# Inside a module - correct
resource "aws_s3_bucket" "telemetry" {
  for_each = local.buckets
  bucket   = each.value
  tags     = { Signal = each.key }  # only what default_tags does not cover
}

resource "aws_vpc" "main" {
  cidr_block = var.vpc_cidr
  tags       = { Name = "${var.cluster_name}-vpc" }
}
```

Do not pass a `tags` variable into modules and do not write `merge()` expressions to combine provider tags with module-level tags. The provider handles the merge.

---

## 7. State Management

### Backend configuration

Each environment has its own state file in S3. Native S3 state locking (Terraform >= 1.11) writes a `.tflock` object next to the state, removing the need for a DynamoDB lock table.

```hcl
# terraform/environments/nonproduction/backend.tf
terraform {
  backend "s3" {
    bucket       = "obs-nonproduction-tf-state"
    key          = "observability-platform/terraform.tfstate"
    encrypt      = true
    region       = "us-east-1"
    use_lockfile = true
  }
}
```

Create the state bucket once, out of band, before the first `terraform init`. The bucket itself must not be managed by the state it contains.

### State isolation

One state file per environment. Never share state between nonproduction and production. Cross-module data flows through explicit outputs and inputs, not `terraform_remote_state`.

### Treat state like a database migration

State operations (`terraform state mv`, `terraform state rm`, `terraform import`) are destructive and irreversible. Before running any state command:

1. Take a manual snapshot of the state file in S3.
2. Run in nonproduction first.
3. Review the plan after the state change to confirm the diff is zero.

### Workspaces vs directory-per-environment

This repository uses directory-per-environment (`environments/nonproduction`, `environments/production`). Do not use Terraform workspaces. Workspaces share a provider and backend configuration; separate directories make the production `default_tags` and backend key explicit and independently reviewable.

### Never store secrets in state

State files are stored in S3 and may be read by anyone with bucket access. Never store credentials in variables that end up in state.

- Passwords: use RDS-managed secrets (Secrets Manager auto-rotation).
- API tokens: store in Secrets Manager under `obs/` and reference them by ARN in External Secrets manifests.
- IAM credentials: use IRSA. No `AWS_ACCESS_KEY_ID` anywhere in the repository.

---

## 8. Modules

### Composition by blast-radius layer

Each module owns exactly one layer. The environment root wires them together by passing outputs from lower layers as inputs to higher layers.

```hcl
module "dns" {
  source            = "../../modules/dns"
  cluster_name      = var.cluster_name
  vpc_id            = module.network.vpc_id          # from layer 1
  zone_name         = var.dns_zone_name
  oidc_provider_arn = module.eks.oidc_provider_arn   # from layer 2
  oidc_provider_url = module.eks.oidc_provider_url   # from layer 2
}
```

Terraform resolves the implicit dependency graph from these references. You do not need explicit `depends_on` between modules when data flows through outputs and inputs.

### Source pinning

Internal modules use relative paths. When consuming a public registry module, pin to a specific version tag. Never use an unpinned source.

```hcl
# Internal module - relative path is correct
source = "../../modules/network"

# Public registry module - pin the version
source  = "terraform-aws-modules/vpc/aws"
version = "5.19.0"
```

### When to create a module vs inline resources

Create a module when:

- The same set of resources appears in more than one environment root with different inputs.
- The resource group has a clear single responsibility that maps to one blast-radius layer.
- The interface (inputs and outputs) is stable and will not change frequently.

Inline resources in the environment root when the resource is environment-specific and will not be reused. Extracting a module for a one-off resource adds indirection without benefit.

### Module contracts

A module's `variables.tf` and `outputs.tf` are its public contract. Changes to these files are breaking changes if they remove or rename existing variables or outputs. Add new optional variables with a `default` rather than making callers update in lockstep.

---

## 9. Resource Design

### Use for_each over count for all non-indexed resources

`count` produces indexed resources (`aws_s3_bucket.telemetry[0]`). Removing an element from the middle of a list shifts every subsequent index, causing Terraform to plan a destroy and recreate of resources that have not changed. `for_each` produces keyed resources (`aws_s3_bucket.telemetry["mimir_blocks"]`); removing a key destroys only that resource.

```hcl
# Good: for_each with a map
locals {
  buckets = {
    mimir_blocks = "${var.cluster_name}-mimir-blocks-${var.environment}"
    loki_chunks  = "${var.cluster_name}-loki-chunks-${var.environment}"
  }
}

resource "aws_s3_bucket" "telemetry" {
  for_each = local.buckets
  bucket   = each.value
}

# Good: conditional resource via for_each
resource "aws_nat_gateway" "main" {
  for_each      = var.enable_nat ? local.nat_subnets : {}
  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = each.value
}
```

Reserve `count` for resources that are naturally indexed by position (subnets across AZs where the index is semantically meaningful and the list is stable).

### Lifecycle rules

Use `prevent_destroy = true` on resources where an accidental destroy would cause data loss or extended outage.

```hcl
resource "aws_s3_bucket" "telemetry" {
  for_each = local.buckets
  bucket   = each.value

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_rds_cluster" "grafana" {
  # ...
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [engine_version]  # allow in-place minor version upgrades
  }
}
```

Use `ignore_changes` only for attributes that change outside Terraform control (for example, RDS minor engine version during auto-upgrade windows). Document why.

### Data sources vs hardcoded values

Use data sources to look up values that exist outside this Terraform state. Hardcode only values that are stable constants.

```hcl
# Good: data source for AZ list - AWS manages this
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)
}

# Good: data source for IAM policy documents - composable and plan-visible
data "aws_iam_policy_document" "eso_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${var.oidc_provider_url}:sub"
      values   = ["system:serviceaccount:external-secrets:external-secrets"]
    }
  }
}
```

### depends_on: use sparingly

Terraform infers dependency from references. Explicit `depends_on` is needed only when a dependency exists that does not flow through a resource attribute reference.

```hcl
# Necessary: the access policy association must wait for the entry to exist
# but the link between them is not expressed in the resource arguments
resource "aws_eks_access_policy_association" "admin" {
  for_each      = local.admin
  cluster_name  = var.cluster_name
  principal_arn = each.value
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
  access_scope { type = "cluster" }
  depends_on    = [aws_eks_access_entry.admin]
}
```

Do not use `depends_on` at the module level. If two modules must apply in order, the later module should take an output from the earlier one as an input, which establishes the dependency implicitly.

---

## 10. Security Patterns

### No real identifiers in the repository

All account IDs in this repository use the placeholder `000000000000`. All real resource identifiers (ARNs, bucket names with account-specific suffixes, role names) use `REPLACE` as the placeholder value in any template or example. Never commit a real AWS account ID, ARN, or credential.

```hcl
# terraform.tfvars (nonproduction)
account_id   = "000000000000"  # placeholder; Atlantis injects the real value via env var
cluster_name = "obs-nonprod"
```

### IRSA scoping

Each in-cluster component has its own IAM role scoped to the minimum set of resources it needs. Do not share an IRSA role between two components.

```hcl
# Good: one role per component, scoped to that component's resources only
resource "aws_iam_role" "eso" {
  name               = "${var.cluster_name}-external-secrets"
  assume_role_policy = data.aws_iam_policy_document.eso_assume.json
}

data "aws_iam_policy_document" "eso_access" {
  statement {
    effect  = "Allow"
    actions = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [
      aws_rds_cluster.grafana.master_user_secret[0].secret_arn,
      "arn:aws:secretsmanager:*:*:secret:obs/*",
    ]
  }
}
```

IRSA trust policies must include both the `sub` and `aud` conditions to prevent confused-deputy attacks.

### Sensitive variables

Mark any variable that carries a value that should not appear in Terraform output or logs.

```hcl
variable "grafana_admin_password" {
  description = "Initial Grafana admin password (rotate after first login)"
  type        = string
  sensitive   = true
}
```

Prefer not passing secrets as variables at all. Fetch them from Secrets Manager at runtime via a data source or use RDS-managed credentials, which keeps the secret out of state.

---

## 11. Testing and Validation

### Pre-merge checks (run locally and in CI)

Format check - fails if any file is not formatted:

```bash
terraform fmt -check -recursive terraform/
```

Format and write (apply formatting):

```bash
terraform fmt -recursive terraform/
```

Validate a module:

```bash
terraform -chdir=terraform/modules/network validate
terraform -chdir=terraform/modules/eks validate
terraform -chdir=terraform/modules/data validate
terraform -chdir=terraform/modules/dns validate
terraform -chdir=terraform/modules/k8s-access validate
```

Validate environment roots:

```bash
terraform -chdir=terraform/environments/nonproduction validate
terraform -chdir=terraform/environments/production validate
```

### tflint

Run tflint from each module directory. Initialize plugins first.

```bash
tflint --init
tflint --recursive --filter terraform/modules/
tflint --recursive --filter terraform/environments/
```

Key rules tflint enforces: unused variables, deprecated argument syntax, missing required arguments, and AWS-specific resource rules when the AWS plugin is loaded.

### checkov

Scan for security misconfigurations before opening a PR:

```bash
checkov -d terraform/ --framework terraform --quiet
```

Common findings to address: S3 buckets without public access blocks, IAM policies with `*` resources, unencrypted storage, missing access logging.

### Terratest

Integration tests for modules live in `terraform/modules/<module>/test/`. They run `terraform init`, `terraform apply`, assert outputs and AWS API state, then `terraform destroy`. Run them against nonproduction only.

```bash
cd terraform/modules/network/test
go test -v -timeout 30m ./...
```

Test one module at a time. Do not run Terratest against production.

### Manual plan review

Every change gets a Terraform plan reviewed through an Atlantis PR comment before apply. The plan is the source of truth for what will change. Read the entire plan, not just the summary line.

---

## 12. Atlantis-Specific Patterns

### How Atlantis runs this repository

Atlantis is configured in `atlantis.yaml` with one project per environment. Each project points to the environment root directory. Atlantis auto-loads `terraform.tfvars` in the project directory, so no custom `workflow` block is needed (ADR-12).

```yaml
projects:
  - name: nonproduction
    dir: terraform/environments/nonproduction
    autoplan:
      enabled: true
      when_modified:
        - "*.tf"
        - "*.tfvars"
        - "../../modules/**/*.tf"
    apply_requirements: [approved, mergeable, undiverged]
```

A PR that touches any module file triggers autoplan for both environments. This surfaces the production blast radius of a module change before the PR is merged.

### PR-based apply only

Never run `terraform apply` from a local workstation against nonproduction or production. The Atlantis server holds the environment credentials. Local applies bypass the plan review gate and create state lock conflicts.

Exception: `terraform init` and `terraform plan` locally for development and debugging are acceptable as long as you do not apply.

### Plan file handling

Atlantis stores plan files ephemerally between the plan and apply steps within the same PR. Do not check plan files (`.tfplan`) into version control.

### Parallelism and blast radius

Atlantis runs plans for both environments in parallel (`parallel_plan: true`) but applies them sequentially (`parallel_apply: false`). This prevents two concurrent applies from racing on overlapping module state. When manually triggering a plan or apply, use `atlantis plan -p nonproduction` to scope to a single project.

### Apply requirements

All three apply requirements must pass before Atlantis allows an apply:

- `approved`: at least one peer review approval on the PR
- `mergeable`: the branch is up to date with main and has no conflicts
- `undiverged`: no new commits have landed on main since the plan ran

If new commits land on main after a plan, re-run `atlantis plan` to refresh the plan against the current state before applying.

---

## 13. Error Handling and Debugging

### Verbose logging

Enable debug logging to trace provider API calls and state operations:

```bash
TF_LOG=DEBUG terraform plan 2>&1 | tee /tmp/tf-debug.log
```

Use `TF_LOG=INFO` for less noise when you only need provider-level operation logs.

### State lock timeouts

If a lock is held after a failed apply, check whether the apply process is still running. If it is not, unlock manually:

```bash
# For S3 native locking (this repository), delete the .tflock object
aws s3 rm s3://obs-nonproduction-tf-state/observability-platform/terraform.tfstate.tflock
```

Verify no other apply is running before removing the lock.

### Recovering from a failed apply

1. Run `terraform plan` to see the current diff between state and reality.
2. If resources were partially created, check the AWS console to determine which resources exist.
3. For resources that exist in AWS but not in state, use `terraform import` to bring them under management.
4. For resources that are in state but no longer exist in AWS, use `terraform state rm` to remove the stale entry.
5. Apply again with a clean plan.

### Importing existing resources

```bash
# Example: import an existing S3 bucket into state
terraform import 'module.data.aws_s3_bucket.telemetry["mimir_blocks"]' obs-nonprod-mimir-blocks-nonproduction

# Example: import an existing IAM role
terraform import module.data.aws_iam_role.eso obs-nonprod-external-secrets
```

After import, run `terraform plan` to confirm the imported resource configuration matches the code. Differences will appear as an in-place update; address them before the next apply.

---

## 14. Good vs Bad: Code Patterns

### Pattern 1: Tag handling

Bad - module-level tag merge that duplicates what the provider already does:

```hcl
# modules/data/s3.tf - do not do this
locals {
  base_tags = merge(var.tags, {
    Environment = var.environment
    Project     = "observability-platform"
    ManagedBy   = "terraform"
  })
}

resource "aws_s3_bucket" "telemetry" {
  for_each = local.buckets
  bucket   = each.value
  tags     = merge(local.base_tags, { Signal = each.key })
}
```

Good - module sets only resource-specific tags; the provider applies `Project`, `Environment`, and `ManagedBy` automatically:

```hcl
# modules/data/s3.tf
resource "aws_s3_bucket" "telemetry" {
  for_each = local.buckets
  bucket   = each.value
  tags     = { Signal = each.key }
}
```

Remove the `tags` variable from the module and the `base_tags` local entirely. If the environment root's provider block has `default_tags`, every resource in that root and all child modules gets those tags.

### Pattern 2: Variable typing

Bad - `type = any` disables all validation and produces confusing plans:

```hcl
variable "access" {
  type    = any
  default = {}
}
```

Good - explicit object type with typed inner lists:

```hcl
variable "access" {
  description = "Principal ARN lists per access tier"
  type = object({
    platform_admin = list(string)
    engineer       = list(string)
    viewer         = list(string)
  })
}
```

Terraform validates the shape at plan time, not at apply time after the first broken resource.

### Pattern 3: Conditional resources

Bad - `count = condition ? 1 : 0` produces index-keyed addresses that shift when the condition changes:

```hcl
resource "aws_kms_key" "bucket" {
  count       = var.enable_kms ? 1 : 0
  description = "Telemetry bucket encryption key"
}

resource "aws_s3_bucket_server_side_encryption_configuration" "telemetry" {
  bucket         = aws_s3_bucket.telemetry.id
  # References aws_kms_key.bucket[0] - breaks if count flips from 1 to 0
  kms_master_key_id = var.enable_kms ? aws_kms_key.bucket[0].arn : null
}
```

Good - branch on the variable directly in the attribute; reserve `for_each` with a conditional map for conditional resource creation:

```hcl
resource "aws_s3_bucket_server_side_encryption_configuration" "telemetry" {
  for_each = aws_s3_bucket.telemetry
  bucket   = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = var.kms_key_arn == null ? "AES256" : "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
  }
}
```

When a resource itself must be conditionally created, use `for_each` with a map that evaluates to empty when the condition is false:

```hcl
resource "aws_nat_gateway" "main" {
  for_each      = { for idx, subnet in local.public_subnet_ids : tostring(idx) => subnet if var.enable_nat }
  subnet_id     = each.value
  allocation_id = aws_eip.nat[each.key].id
}
```

### Pattern 4: Module dependencies

Bad - passing raw resource ARNs across modules breaks encapsulation and creates hidden dependencies:

```hcl
# environment root - do not reference internal resource addresses across modules
module "dns" {
  source            = "../../modules/dns"
  oidc_provider_arn = module.eks.aws_iam_openid_connect_provider_eks_arn  # internal address leaked
}
```

Good - modules expose outputs with stable names; callers use those outputs:

```hcl
# modules/eks/outputs.tf
output "oidc_provider_arn" {
  description = "OIDC provider ARN for IRSA trust policies in downstream modules"
  value       = aws_iam_openid_connect_provider.eks.arn
}

# environment root
module "dns" {
  source            = "../../modules/dns"
  oidc_provider_arn = module.eks.oidc_provider_arn  # stable output name
}
```

If the `eks` module changes its internal resource name from `aws_iam_openid_connect_provider.eks` to `aws_iam_openid_connect_provider.main`, only `outputs.tf` changes. The environment root is unaffected.

### Pattern 5: Secret handling

Bad - hardcoded credential or plaintext secret in configuration:

```hcl
resource "aws_db_instance" "grafana" {
  username = "grafana"
  password = "supersecret123"  # stored in state, visible in plan output
}

variable "slack_webhook_url" {
  type    = string
  default = "https://hooks.slack.com/services/T00000000/B00000000/REPLACE"
}
```

Good - RDS-managed credentials for the database; Secrets Manager data source for runtime secrets:

```hcl
resource "aws_rds_cluster" "grafana" {
  manage_master_user_password = true  # RDS rotates and stores the credential in Secrets Manager
  master_username             = "grafana"
}

# For runtime secrets: store the ARN as an output, sync into the cluster via External Secrets
output "grafana_db_secret_arn" {
  description = "Secrets Manager ARN of the RDS-managed credential"
  value       = aws_rds_cluster.grafana.master_user_secret[0].secret_arn
}
```

Kubernetes workloads fetch the secret at runtime through External Secrets Operator, not through Terraform.

---

## 15. Pre-Commit Checklist

Run through this list before opening a PR. Atlantis will plan on PR open, but catching issues locally is faster.

- [ ] `terraform fmt -recursive terraform/` applied with no diff remaining
- [ ] `terraform validate` passes in all affected environment directories
- [ ] `tflint --recursive` passes with no errors
- [ ] `checkov -d terraform/ --framework terraform --quiet` passes or all findings are reviewed and accepted
- [ ] No real AWS account IDs in any file (`000000000000` for account IDs, `REPLACE` for real ARNs)
- [ ] No plaintext secrets or credentials in any file
- [ ] New variables have explicit `type`, `description`, and `default` (if optional)
- [ ] Sensitive outputs carry `sensitive = true`
- [ ] Module changes reviewed against the blast-radius table: which downstream modules may break
- [ ] `for_each` used instead of `count` for all non-indexed resources
- [ ] No `base_tags` locals or `merge()` tag expressions inside modules
- [ ] No `helm_release` resources added to any module
- [ ] No `depends_on` at the module level
- [ ] PR goes through Atlantis: no direct `terraform apply` from local workstation

---

## 16. Golden Rules

**1. Know your blast-radius layer before touching any file.** A change in `network` can destroy the VPC. A change in `k8s-access` affects only login. Read AGENTS.md, identify the layer, and scope the PR to that layer.

**2. State is shared state.** Treat every `terraform state` operation like a database migration: back up first, run in nonproduction first, verify with a clean plan afterward.

**3. Plan before you apply.** The plan is the contract. Read every resource in the diff, not just the count at the bottom. A plan showing 3 to destroy and 3 to create where you expected 0 to destroy is a signal to stop.

**4. Variables describe what, not how.** A variable named `single_nat_gateway` communicates a cost-vs-HA tradeoff. A variable named `nat_gateway_count` leaks the implementation. The module decides how to implement the tradeoff; the caller declares the intent.

**5. Modules are contracts, not scripts.** A module's `variables.tf` and `outputs.tf` are stable interfaces. Internal resource names, locals, and data sources are implementation details. Change them freely; change the interface with care and a deprecation path when callers exist.

---

## 17. References

- HashiCorp Terraform documentation: https://developer.hashicorp.com/terraform/docs
- Terraform style guide: https://developer.hashicorp.com/terraform/language/style
- AWS provider documentation: https://registry.terraform.io/providers/hashicorp/aws/latest/docs
- S3 native state locking (Terraform 1.11): https://developer.hashicorp.com/terraform/language/backend/s3
- tflint documentation: https://github.com/terraform-linters/tflint
- tflint AWS ruleset: https://github.com/terraform-linters/tflint-ruleset-aws
- Terratest documentation: https://terratest.gruntwork.io/docs/
- Checkov documentation: https://www.checkov.io/1.Welcome/What-is-Checkov.html
- Atlantis documentation: https://www.runatlantis.io/docs/
- IRSA documentation: https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html
- EKS Pod Identity: https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html
