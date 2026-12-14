output "state_bucket" {
  description = "The bucket infra/aws keeps its state in. Pass it to terraform init there with -backend-config."
  value       = aws_s3_bucket.state.bucket
}

output "role_arns" {
  description = "The roles GitHub Actions assumes. The workflows build these ARNs from the AWS_ACCOUNT_ID secret."
  value       = { for name, role in aws_iam_role.github : name => role.arn }
}

output "github_oidc_provider_arn" {
  description = "GitHub's OIDC identity provider in this account."
  value       = local.github_oidc_provider_arn
}
