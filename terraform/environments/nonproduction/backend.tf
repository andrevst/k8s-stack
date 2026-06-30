# Remote state in S3 with a DynamoDB lock table, one state key per environment.
# Mirrors the prior platform's backend convention. Create the bucket and lock
# table once, out of band, before the first init (see terraform/README.md).
terraform {
  backend "s3" {
    bucket         = "obs-nonproduction-tf-state"
    key            = "observability-platform/terraform.tfstate"
    encrypt        = true
    region         = "us-east-1"
    dynamodb_table = "obs-nonproduction-tf-locktable"
  }
}
