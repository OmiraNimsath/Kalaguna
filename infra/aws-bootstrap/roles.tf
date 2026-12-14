# GitHub Actions gets into AWS with OIDC. For each job, GitHub issues a short
# token that says which repository, branch or environment the job runs for.
# AWS checks the token against the provider below and the role's trust
# policy, then hands out credentials that last at most a few hours. Nothing
# secret is stored in GitHub.
#
# Three roles, one for each kind of job:
#
#   kalaguna-github-plan     terraform plan for infra/aws. Read-only. Used by
#                            pull requests and by the plan step before a
#                            deploy or destroy.
#   kalaguna-github-deploy   creates and destroys the proof, and promotes to
#                            production. Only jobs in the protected `aws`
#                            environment, which waits for the owner's approval.
#   kalaguna-github-deliver  runs builds and promotions to staging on the
#                            proof instance through Systems Manager. Only
#                            pushes to develop and runs started from it.

locals {
  oidc_host = "token.actions.githubusercontent.com"

  # The token's subject ("sub") claim, for each kind of job. The repository
  # uses GitHub's immutable subject (use_immutable_subject in
  # gh api repos/OWNER/NAME/actions/oidc/customization/sub), which writes the
  # owner's and repository's numeric IDs next to their names. A repository
  # created later under the same name has other IDs, so it gets nothing.
  github_owner         = split("/", var.github_repository)[0]
  github_name          = split("/", var.github_repository)[1]
  subject_prefix       = "repo:${local.github_owner}@${var.github_owner_id}/${local.github_name}@${var.github_repository_id}"
  subject_pull_request = "${local.subject_prefix}:pull_request"
  subject_develop      = "${local.subject_prefix}:ref:refs/heads/develop"
  subject_main         = "${local.subject_prefix}:ref:refs/heads/main"
  subject_environment  = "${local.subject_prefix}:environment:${var.github_environment}"

  # refs: the branches a job must run from, when the subject does not say.
  # An environment's subject names the environment but not the branch, so
  # the deploy role also checks the token's ref claim.
  roles = {
    plan = {
      description  = "GitHub Actions: terraform plan for the Kalaguna AWS proof (read-only)"
      subjects     = [local.subject_pull_request, local.subject_develop, local.subject_main]
      refs         = []
      session_secs = 3600
    }
    deploy = {
      description = "GitHub Actions: create, destroy and promote the Kalaguna AWS proof (approved jobs only)"
      subjects    = [local.subject_environment]
      refs        = ["refs/heads/develop", "refs/heads/main"]
      # Applying and then waiting for the instance to set itself up can
      # take well over an hour.
      session_secs = 7200
    }
    deliver = {
      description  = "GitHub Actions: build and promote to staging on the Kalaguna AWS proof"
      subjects     = [local.subject_develop]
      refs         = []
      session_secs = 3600
    }
  }

  github_oidc_provider_arn = (
    var.github_oidc_provider_exists
    ? data.aws_iam_openid_connect_provider.github[0].arn
    : aws_iam_openid_connect_provider.github[0].arn
  )

  proof_role_arn     = "arn:${local.partition}:iam::${local.account}:role/kalaguna-proof-*"
  proof_profile_arn  = "arn:${local.partition}:iam::${local.account}:instance-profile/kalaguna-proof-*"
  proof_instance_arn = "arn:${local.partition}:ec2:${var.region}:${local.account}:instance/*"
  run_script_arn     = "arn:${local.partition}:ssm:${var.region}::document/AWS-RunShellScript"
}

resource "aws_iam_openid_connect_provider" "github" {
  count = var.github_oidc_provider_exists ? 0 : 1

  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.github_oidc_provider_exists ? 1 : 0

  url = "https://${local.oidc_host}"
}

data "aws_iam_policy_document" "trust" {
  for_each = local.roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = each.value.subjects
    }

    dynamic "condition" {
      for_each = length(each.value.refs) > 0 ? [each.value.refs] : []

      content {
        test     = "StringEquals"
        variable = "${local.oidc_host}:ref"
        values   = condition.value
      }
    }
  }
}

resource "aws_iam_role" "github" {
  for_each = local.roles

  name                 = "kalaguna-github-${each.key}"
  description          = each.value.description
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = each.value.session_secs
}

# --- What each role may do ---------------------------------------------------

# Reading and locking infra/aws's state. Every role that runs Terraform needs it.
data "aws_iam_policy_document" "state_read" {
  statement {
    sid       = "ListTheStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }

  statement {
    sid       = "ReadTheState"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_key}*"]
  }

  statement {
    sid       = "TakeTheStateLock"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_key}.tflock"]
  }
}

# Running commands on the proof instance through Systems Manager: only on
# instances tagged Project=kalaguna, and only with the standard shell document.
data "aws_iam_policy_document" "run_on_proof" {
  statement {
    sid       = "FindTheProofInstance"
    actions   = ["ec2:DescribeInstances", "ssm:DescribeInstanceInformation"]
    resources = ["*"]
  }

  statement {
    sid       = "RunCommandsOnTheProofInstance"
    actions   = ["ssm:SendCommand"]
    resources = [local.proof_instance_arn]

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Project"
      values   = ["kalaguna"]
    }
  }

  statement {
    sid       = "WithTheShellScriptDocument"
    actions   = ["ssm:SendCommand"]
    resources = [local.run_script_arn]
  }

  statement {
    sid       = "ReadCommandResults"
    actions   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations"]
    resources = ["*"]
  }
}

# plan: read what infra/aws manages, nothing more.
data "aws_iam_policy_document" "plan" {
  source_policy_documents = [data.aws_iam_policy_document.state_read.json]

  statement {
    sid       = "DescribeEc2"
    actions   = ["ec2:Describe*", "ec2:Get*"]
    resources = ["*"]
  }

  statement {
    sid = "ReadTheProofRole"
    actions = [
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListRoleTags",
      "iam:ListInstanceProfilesForRole",
      "iam:GetInstanceProfile",
      "iam:ListInstanceProfileTags",
    ]
    resources = [local.proof_role_arn, local.proof_profile_arn]
  }
}

# deploy: create, change and destroy the proof.
data "aws_iam_policy_document" "deploy" {
  source_policy_documents = [
    data.aws_iam_policy_document.run_on_proof.json,
  ]

  statement {
    sid       = "ListTheStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }

  statement {
    sid       = "ReadAndWriteTheState"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_key}*"]
  }

  # The proof's VPC, subnet, security group, route table and instance. EC2's
  # actions are many and tag-based limits do not cover all of them, so EC2
  # is allowed in the proof's region only, with the two guards below.
  statement {
    sid       = "ManageEc2InTheProofRegion"
    actions   = ["ec2:*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  # Guard 1: instances and disks not tagged Project=kalaguna (other
  # projects' machines) cannot be stopped, terminated, changed or deleted.
  statement {
    sid    = "LeaveOtherInstancesAlone"
    effect = "Deny"
    actions = [
      "ec2:TerminateInstances",
      "ec2:StopInstances",
      "ec2:RebootInstances",
      "ec2:ModifyInstanceAttribute",
      "ec2:DeleteVolume",
      "ec2:DetachVolume",
    ]
    resources = [
      "arn:${local.partition}:ec2:*:*:instance/*",
      "arn:${local.partition}:ec2:*:*:volume/*",
    ]

    condition {
      test     = "StringNotEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["kalaguna"]
    }
  }

  # Guard 2: only the proof's instance types can be launched, so a mistake
  # cannot start something expensive.
  statement {
    sid       = "OnlyTheProofInstanceTypes"
    effect    = "Deny"
    actions   = ["ec2:RunInstances"]
    resources = ["arn:${local.partition}:ec2:*:*:instance/*"]

    condition {
      test     = "StringNotEquals"
      variable = "ec2:InstanceType"
      values   = var.allowed_instance_types
    }
  }

  # The instance's own role (infra/aws/iam.tf), and nothing else in IAM.
  statement {
    sid = "ManageTheProofRole"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:ListRoleTags",
      "iam:GetRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:GetInstanceProfile",
      "iam:TagInstanceProfile",
      "iam:UntagInstanceProfile",
      "iam:ListInstanceProfileTags",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
    ]
    resources = [local.proof_role_arn, local.proof_profile_arn]
  }

  # The instance's role may only ever get the Systems Manager policy. Without
  # this limit, the deploy role could attach AdministratorAccess to a role,
  # hand it to an instance, and so give itself more than it was granted.
  statement {
    sid       = "AttachOnlyTheSsmPolicy"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = [local.proof_role_arn]

    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = ["arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"]
    }
  }

  statement {
    sid       = "PassTheProofRoleToEc2Only"
    actions   = ["iam:PassRole"]
    resources = [local.proof_role_arn]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }
}

# deliver: run builds and promotions to staging on the proof instance.
data "aws_iam_policy_document" "deliver" {
  source_policy_documents = [data.aws_iam_policy_document.run_on_proof.json]
}

locals {
  role_policies = {
    plan    = data.aws_iam_policy_document.plan.json
    deploy  = data.aws_iam_policy_document.deploy.json
    deliver = data.aws_iam_policy_document.deliver.json
  }
}

resource "aws_iam_role_policy" "github" {
  for_each = local.role_policies

  name   = "kalaguna-github-${each.key}"
  role   = aws_iam_role.github[each.key].id
  policy = each.value
}
