# infra/aws-bootstrap

The one-time setup that lets GitHub Actions run [infra/aws](../aws/README.md) without any AWS keys stored in GitHub. [Decision 0015](../../docs/decisions/0015-deploy-the-aws-environment-from-github-actions.md) explains why.

It is applied once, by hand, from a laptop. It changes rarely after that.

## What it creates

| Resource | Why |
|---|---|
| S3 bucket `kalaguna-tfstate-<account ID>` | infra/aws's Terraform state, so every Actions run and every laptop sees the same record of what exists. Private, encrypted, versioned (old versions kept 30 days), TLS only. Protected from `terraform destroy` |
| GitHub's OIDC identity provider | Lets AWS trust the short tokens GitHub issues to each job. An account can have only one; if it already exists, set `github_oidc_provider_exists = true` |
| Role `kalaguna-github-plan` | Read-only, for `terraform plan`. Pull requests, and runs from `develop` or `main` |
| Role `kalaguna-github-deploy` | Creates and destroys the proof, and promotes to production. Only jobs in the protected `aws` environment, from `develop` or `main` |
| Role `kalaguna-github-deliver` | Runs builds and promotions to staging on the proof instance, through Systems Manager. Only pushes to `develop` and runs started from it |

Every role checks two things in the token:
- the audience (`sts.amazonaws.com`)
- the job's subject: the repository, then the pull request, branch or environment. This repository uses GitHub's **immutable subject**, which writes the owner's and repository's numeric IDs next to their names: `repo:OmiraNimsath@176001150/Kalaguna@1491829543:...`. A repository created later under the same name has other IDs, so it gets nothing. `gh api repos/OWNER/NAME/actions/oidc/customization/sub` shows the prefix GitHub uses

The deploy role also checks the token's branch (`ref`): `develop` or `main` only.

The **deploy** role is the only one that can change anything, and it has guards:
- EC2 actions only in the proof's region
- other projects' instances and disks (not tagged `Project=kalaguna`) cannot be stopped, terminated, changed or deleted
- only `t3a.xlarge` and `t3.xlarge` can be launched
- in IAM, only the proof's own role and instance profile. That role can only ever be given `AmazonSSMManagedInstanceCore`, so the deploy role cannot give itself more rights by passing a stronger role to an instance

IAM Access Analyzer finds no errors in these policies. Its one warning is left on purpose: the plan role trusts pull requests from any branch of this repository. It is read-only, pull requests from forks get no token at all, and it lets every infrastructure change show its plan before merging.

## Applying it

From this folder, signed in with short-lived credentials (`aws login --profile <profile>`, then set `AWS_PROFILE`):

```bash
aws iam list-open-id-connect-providers     # GitHub's provider already there? Then add -var github_oidc_provider_exists=true
terraform init
terraform plan -out=bootstrap.tfplan       # 14 to add
terraform apply bootstrap.tfplan
terraform output
```

Its own state stays here, in `terraform.tfstate`, which Git ignores. Keep that file. If it is lost, the resources can be brought back under Terraform with `terraform import`.

## Then, in GitHub

Repository **Settings**:

1. **Secrets and variables → Actions → New repository secret:** `AWS_ACCOUNT_ID`, the 12-digit account number. The workflows build the role ARNs and the bucket name from it. As a secret, it is masked in every log.
2. **Environments → New environment:** `aws`.
   - **Required reviewers:** the owner. Every apply, destroy and promotion to production waits for this approval.
   - **Deployment branches and tags:** selected branches, `develop` and `main`.

## Taking it away again

The state bucket refuses `terraform destroy` while it is protected. Destroy infra/aws first, then empty the bucket (all versions), remove the `prevent_destroy` line in [state.tf](state.tf), and destroy this.
