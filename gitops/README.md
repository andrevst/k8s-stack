# GitOps - ArgoCD app-of-apps for the observability cluster

Everything that runs inside the cluster is reconciled from this directory by ArgoCD (ARCHITECTURE ADR-1, ADR-8). Terraform stops at the AWS boundary; this tree owns the rest.

## Layout

```
gitops/
  bootstrap/<env>/        # AppProject + root Application (the only manual applies)
  apps/<env>/             # one child Application per platform component
  values/<env>/           # Helm values, wired to terraform outputs
  manifests/<env>/        # raw manifests (Karpenter NodePools/EC2NodeClass)
```

`production` mirrors `nonproduction`; create it by cloning the three `nonproduction` directories when the production cluster is bootstrapped, changing only the destination name, namespace-agnostic values (bucket names, role ARNs, hostnames), and sync policy if production wants manual sync for the LGTM apps.

## Guardrails (lessons carried into this tree, ARCHITECTURE §11)

- **Explicit destinations.** Every Application sets `destination.name: obs-nonprod` — never the in-cluster `https://kubernetes.default.svc` URL. The bootstrap registers the local cluster under that name, and the AppProject only permits that destination, so a manifest applied to the wrong ArgoCD fails instead of landing in the wrong cluster.
- **`targetRevision: HEAD` on Git sources.** Sync automation must also hard-refresh; trusting cached sync status masked failed rollouts on the prior platform.
- **No manual `kubectl apply` of Applications.** The root app is the single entry point; children change via PR.

## Bootstrap (once per cluster, after `terraform apply`)

```bash
# 1. Install ArgoCD (the one Helm bootstrap outside GitOps)
helm upgrade --install argocd argo/argo-cd -n argocd --create-namespace

# 2. Register the local cluster under its explicit name
argocd cluster add <kubecontext> --name obs-nonprod --in-cluster

# 3. Fill values/<env>/*.yaml REPLACE markers from terraform output, then:
kubectl apply -f bootstrap/nonproduction/project.yaml
kubectl apply -f bootstrap/nonproduction/root.yaml
```

From here ArgoCD reconciles Karpenter (controller + NodePools), the add-ons, and the LGTM stack. The `REPLACE` markers in `values/` come from the terraform outputs (`karpenter_controller_role_arn`, `component_irsa_role_arns`, `telemetry_bucket_names`, `grafana_db_endpoint`, `external_dns_role_arn`, `cert_manager_role_arn`).

## Components (SCENARIO-NOTES §3 workload inventory)

| App | Namespace | Chart source |
|-----|-----------|--------------|
| karpenter + karpenter-resources | karpenter | public.ecr.aws + raw manifests |
| aws-load-balancer-controller | kube-system | eks-charts |
| cert-manager | cert-manager | jetstack |
| external-dns | external-dns | kubernetes-sigs |
| external-secrets | external-secrets | external-secrets.io |
| metrics-server | kube-system | metrics-server |
| headlamp | headlamp | headlamp |
| otel-gateway | otel-gateway | open-telemetry |
| mimir | mimir | grafana (mimir-distributed) |
| loki | loki | grafana |
| tempo | tempo | grafana (tempo-distributed) |
| grafana | grafana | grafana |

Chart `targetRevision`s are pinned; verify each against its chart repository at bootstrap and bump deliberately via PR.
