output "access_entry_principals" {
  description = "Principal ARNs granted access, by tier"
  value = {
    platform_admin = keys(local.admin)
    engineer       = keys(local.engineer)
    viewer         = keys(local.viewer)
  }
}
