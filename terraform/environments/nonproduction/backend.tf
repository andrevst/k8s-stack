# Remote state in S3 with native S3 state locking, one state key per
# environment. Native locking (use_lockfile, Terraform >= 1.10, GA in 1.11)
# writes a conditional-write .tflock object next to the state, so no DynamoDB
# lock table is needed. Create the bucket once, out of band, before the first
# init (see terraform/README.md).
terraform {
  backend "s3" {
    bucket       = "obs-nonproduction-tf-state"
    key          = "observability-platform/terraform.tfstate"
    encrypt      = true
    region       = "us-east-1"
    use_lockfile = true
  }
}
