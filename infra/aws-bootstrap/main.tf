# One-time setup that lets GitHub Actions run infra/aws without any AWS keys
# stored in GitHub. It is applied once, by hand, from a laptop signed in with
# `aws login`. README.md here explains how, and decision 0015 explains why.
#
# It creates:
#   - an S3 bucket for infra/aws's Terraform state: private, encrypted,
#     versioned, and reachable over TLS only
#   - GitHub's OIDC identity provider, unless the account already has one
#   - three roles that jobs in this repository can assume for a short session
#     with GitHub's OIDC token (roles.tf), each allowed only what its job needs
#
# Its own state stays local (terraform.tfstate here, ignored by Git). It is
# created once and rarely changes; if the state is ever lost, the resources
# can be brought back under Terraform with `terraform import`.

terraform {
  required_version = ">= 1.10, < 2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = "kalaguna"
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  account   = data.aws_caller_identity.current.account_id
  partition = data.aws_partition.current.partition

  # The account ID makes the name unique across AWS. Workflows rebuild the
  # name from the AWS_ACCOUNT_ID secret, so it never appears in the logs.
  state_bucket = "kalaguna-tfstate-${local.account}"

  # Where infra/aws keeps its state. With use_lockfile, Terraform locks it
  # by writing a second object next to it, with .tflock added to the key.
  state_key = "aws-proof/terraform.tfstate"
}
