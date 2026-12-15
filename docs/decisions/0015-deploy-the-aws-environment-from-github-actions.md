# 0015. GitHub Actions deploys the AWS environment, with OIDC and no stored keys

- Date: 2026-12-14
- Status: accepted

## Context

The AWS proof was first run by hand. Terraform ran from a laptop with a short-lived `aws login` session, and its state lived on that laptop. That works for one person on one evening, but it is not how a team deploys:
- nothing records who deployed what, or when
- the state exists on one machine only
- nothing reviews a change before it reaches AWS

A production setup runs the same Terraform from a pipeline. PROJECT_PLAN.md already named a GitHub Actions OIDC role as one way to get short-lived credentials.

Two things had to be solved:

- **Credentials.** Storing AWS access keys as GitHub secrets is the common shortcut, and the thing this project avoids: they live forever and work from anywhere. GitHub's OIDC tokens can be exchanged for a role session instead. Each token lasts minutes, names the repository, branch or environment of the job, and can be trusted only for that.
- **State.** An Actions runner starts empty every time. Without shared state, the run that destroys could not see what the run that created made.

Keeping the environment up all the time was ruled out. A single instance costs about $80 a month. A real production setup on EKS, across zones, with a load balancer and a NAT gateway, costs about $250 to $300 a month.

## Decision

- **infra/aws-bootstrap**, applied once by hand, creates:
  - an S3 bucket for infra/aws's state (versioned, encrypted, private, TLS only, with S3's own lock file)
  - GitHub's OIDC provider
  - three roles, one for each kind of job, each allowed only what that job needs:
    - **plan:** read-only, for pull requests
    - **deploy:** create, destroy and promote to production, only in the protected `aws` environment
    - **deliver:** builds and promotions to staging through Systems Manager, only from `develop`
- **`.github/workflows/aws.yml`** plans every pull request that changes infra/aws. It deploys or destroys when started by hand, after the owner approves in the `aws` environment. After applying, it waits for the instance's setup to finish and reports the API's address.
- **`.github/workflows/aws-delivery.yml`** builds forecast-api on the AWS cluster when a push to `develop` changes it, and promotes on request. Promotion to production needs the same approval. Commands reach the instance through Systems Manager, so no port is opened for them.
- The account ID is the only GitHub secret. Role ARNs and the bucket name are built from it, so it is masked in every log.
- The environment is still created for a demonstration and destroyed after it. The pipeline makes that repeatable and reviewable, not permanent.

## Consequences

- No AWS key exists anywhere: not in GitHub, not on the laptop. Every session expires within two hours.
- Each deploy and destroy has a record: who started it, who approved it, the plan, and the output.
- Staging and production promotions on AWS follow the same rule as on the laptop: the same release moves on, and nothing is rebuilt. Production needs approval.
- The reviewer approves the plan printed by the plan job; the apply job then plans again and applies. With one person deploying, nothing changes in between. A team would pass the saved plan from one job to the other, but in a public repository that plan file, which contains the account ID, would be downloadable by anyone.
- The deploy role can do anything with EC2 in the proof's region, because EC2's actions do not all support tag-based limits. Two guards narrow it: other projects' instances and disks cannot be stopped, terminated or deleted, and only two small instance types can be launched. A team would tighten it further from the actions CloudTrail records during a real run.
- The plan role trusts pull requests from any branch of this repository, which IAM Access Analyzer flags. It is read-only, and forks get no token.
- The laptop cluster is still built by hand (docs/runbook.md, "Building a new version"), because GitHub cannot reach it. The AWS environment can be reached through Systems Manager, so it is built automatically.
- Setting it up needs a one-time bootstrap, a repository secret and a protected environment. infra/aws-bootstrap/README.md lists them.
