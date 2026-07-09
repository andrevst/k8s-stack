# Remote state in S3 with native S3 state locking, one state key per
# environment. Same pattern as nonproduction; separate bucket so a production
# state operation can never touch nonproduction state (and vice versa). Create
# the bucket once, out of band, before the first init (see terraform/README.md).
terraform {
  backend "s3" {
    bucket       = "obs-production-tf-state"
    key          = "observability-platform/terraform.tfstate"
    encrypt      = true
    region       = "us-east-1"
    use_lockfile = true
  }
}
