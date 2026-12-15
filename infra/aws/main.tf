# The AWS proof: one EC2 instance running the same k3d and OpenRiti setup as
# the laptop, for one evening. Decision 0005 explains why; README.md here
# explains how to run it. GitHub Actions runs it (.github/workflows/aws.yml,
# decision 0015); a laptop can too.
#
# Everything here is created from nothing and only looks up two things it
# does not own: the Ubuntu image and the zones that offer the instance type.
# Nothing else in the account is read or changed.

terraform {
  required_version = ">= 1.10, < 2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # The state lives in S3, in the bucket infra/aws-bootstrap creates, so
  # GitHub Actions and a laptop share one record of what exists. S3 also
  # holds the lock (use_lockfile), so two runs cannot change it at once.
  # The bucket's name contains the account ID, so it is given at init:
  #   terraform init -backend-config="bucket=kalaguna-tfstate-<account ID>"
  backend "s3" {
    key          = "aws-proof/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

locals {
  name = "kalaguna-proof"

  # Every resource carries this tag, so the cost check afterwards can filter
  # on it.
  tags = {
    Project = "kalaguna"
  }
}

# Credentials come from the environment (an SSO session or other
# short-lived credentials), never from this code or a variables file.
provider "aws" {
  region = var.region

  default_tags {
    tags = local.tags
  }
}
