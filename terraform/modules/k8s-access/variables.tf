variable "cluster_name" {
  description = "Full EKS cluster name to attach Access Entries to"
  type        = string
}

# Learning applied: the prior platform's k8s-access module keys entries by IAM
# username and builds arn:aws:iam::ACCOUNT:user/NAME. This platform leads with
# IAM Identity Center (ADR-6), so principals are passed as full ARNs and can be
# either IAM users or Identity Center permission-set roles
# (arn:aws:iam::ACCOUNT:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_...).
variable "access" {
  description = "Principal ARNs per access tier"
  type = object({
    platform_admin = optional(list(string), []) # full cluster admin
    engineer       = optional(list(string), []) # namespaced exec/read, scoped write
    viewer         = optional(list(string), []) # read-only, includes Grafana/Headlamp operators
  })
  default = {}
}
