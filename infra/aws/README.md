# infra/aws

Terraform for the AWS proof: the same k3d and OpenRiti setup as the laptop, on one EC2 instance, for one evening. Three decision records explain the choices:
- [0005](../../docs/decisions/0005-ec2-and-k3d-for-the-aws-proof.md): why it is EC2 and not EKS
- [0014](../../docs/decisions/0014-public-api-through-nginx-on-port-80.md): how the API is reached from outside
- [0015](../../docs/decisions/0015-deploy-the-aws-environment-from-github-actions.md): why GitHub Actions deploys it

GitHub Actions creates and destroys it ([.github/workflows/aws.yml](../../.github/workflows/aws.yml)), and delivers new versions of forecast-api to it ([aws-delivery.yml](../../.github/workflows/aws-delivery.yml)). GitHub holds no AWS keys: each job signs in with GitHub's OIDC token, through roles that [infra/aws-bootstrap](../aws-bootstrap/README.md) creates once. A laptop can run the same Terraform too.

## What it creates

| Resource | Why |
|---|---|
| VPC `10.100.0.0/16` (clear of k3s's `10.42` and `10.43` ranges), one public subnet, an internet gateway and a route table | Its own network, so nothing else in the account is touched. No NAT gateway, load balancer or Elastic IP, which bill by the hour and keep billing when forgotten |
| The VPC's default security group, with its rules removed | Nothing uses it; this closes it |
| Security group `kalaguna-proof` | Inbound TCP 80 only, from `api_allowed_cidrs`. No SSH. All outbound |
| IAM role and instance profile | `AmazonSSMManagedInstanceCore` only: Session Manager shells, port forwarding and commands, nothing else |
| EC2 `t3a.xlarge`, Ubuntu 24.04 LTS | 50 GB encrypted gp3 disk, deleted with the instance. No key pair. IMDSv2 only, with one network hop, so containers cannot reach the instance's credentials. CPU credits unlimited, so builds are not slowed down |

Every resource is tagged `Project=kalaguna`. The only things it looks up and does not own are the Ubuntu image and the zones that offer the instance type.

The state is kept in S3 (`kalaguna-tfstate-<account ID>`, key `aws-proof/terraform.tfstate`), so GitHub Actions and a laptop share one record of what exists. S3 also holds the lock, so two runs cannot change it at once.

## What the instance does on first boot

1. **The self-destruct comes first** ([user-data.sh.tftpl](user-data.sh.tftpl)). It writes a deadline `lifetime_hours` from now (8 by default) and a systemd timer that checks it every minute, so a reboot does not reset it. A scheduled `shutdown` is a second guard. Powering off terminates the instance and deletes its disk, even if nobody destroys it.
2. It clones this repository at `git_ref` to `/opt/kalaguna` and runs [bootstrap.sh](bootstrap.sh), which:
   - installs Docker Engine from Docker's repository, plus jq and nginx
   - installs k3d 5.9.0, kubectl 1.36.8, Helm 3.22.2 and k6 2.4.0, the laptop's versions, each checked against its publisher's SHA-256
   - raises the inotify limit, as on the laptop
   - puts nginx on port 80, passing `/forecast-api-api/` to production only, with a limit of 20 requests a second per address
   - runs `scripts/setup.sh --install-openriti`, the same setup as the laptop

Everything is logged to `/var/log/kalaguna-setup.log`, which ends with `KALAGUNA SETUP FINISHED` or `KALAGUNA SETUP FAILED`. On the laptop, OpenRiti's install took about 11 minutes and the rest of the setup about 20.

## Cost

About $0.70 for a 6-hour evening, at most $1.40 with CPU credits; the budget is $5. Section 12 of [PROJECT_PLAN.md](../../PROJECT_PLAN.md#12-aws-proof-deployment) has the breakdown. If the instance ends itself, the VPC, security groups and IAM role stay until they are destroyed, but they cost nothing. The state bucket costs fractions of a cent a month.

## Deploying it with GitHub Actions

Once [infra/aws-bootstrap](../aws-bootstrap/README.md) has been applied, and the repository has the `AWS_ACCOUNT_ID` secret and the protected `aws` environment it describes:

1. **Actions → AWS environment → Run workflow**, from `develop`, with **deploy**.
2. The **Plan** job prints what Terraform will create. Read it.
3. The **Apply** job waits for approval: **Review deployments → aws → Approve and deploy**.
4. It applies, then waits for the instance to finish setting itself up, which takes 30 to 60 minutes. The run's summary gives the public API's address when it is done. The `aws` environment's page links to it too.

To destroy it: the same workflow with **destroy**, and approve again.

A pull request that changes `infra/aws` gets a plan automatically, with the read-only role.

### Delivering new versions

While the environment runs, a push to `develop` that changes `forecast-api/` builds the new version on the AWS cluster. OpenRiti then deploys it to development. **Actions → Deliver to AWS → Run workflow** does the rest:

| Step | What it runs on the instance | Approval |
|---|---|---|
| `build` | `scripts/build.sh`: build from `develop`, wait for development | No |
| `promote to staging` | `scripts/promote.sh staging` | No |
| `promote to production` | `scripts/promote.sh production` | Yes, in the `aws` environment |

Each runs through Systems Manager ([scripts/aws-run.sh](../../scripts/aws-run.sh)), so the cluster needs no open port. With no environment running, there is nothing to deliver to, and the run says so and succeeds.

## Using it

These need the AWS CLI with the **Session Manager plugin** on the laptop, signed in with short-lived credentials (`aws login --profile <profile>`, then `export AWS_PROFILE=<profile>`). Stop the local cluster first (`k3d cluster stop openchoreo`): port forwarding uses the same local ports.

- **The API:** the address in the run's summary, in a browser or with `curl`. `http://<public IP>/` redirects to the list of districts.
- **Commands on the instance**, without opening a shell: `echo 'kubectl get pods -A' | scripts/aws-run.sh`.
- **A shell:** `aws ssm start-session --region ap-south-1 --target <instance ID>`, then `sudo -i`. The instance ID is on the EC2 console, or `terraform output -raw instance_id` after a laptop init (below).
- **The portal, Grafana and Argo:** port forwards, one terminal each, for ports `8080`, `11080` and `10081`:
  ```bash
  aws ssm start-session --region ap-south-1 --target <instance ID> \
    --document-name AWS-StartPortForwardingSession --parameters "portNumber=8080,localPortNumber=8080"
  ```
  Then open the same addresses as on the laptop: http://openchoreo.localhost:8080, http://grafana.openchoreo.localhost:11080 and http://localhost:10081.

  On Windows, Hyper-V or WSL can reserve a block of ports that includes 8080 (`netsh interface ipv4 show excludedportrange protocol=tcp`), and the forward then never opens. Either restart the service that holds the reservation, in an administrator PowerShell (`net stop winnat`, then `net start winnat`), or forward to a free local port such as 18080 and use it as the browser's HTTP proxy. With the proxy, the portal and its login page still see `:8080`, which their redirects need.
- **Discord alerts:** setup skips the webhook, because it has no terminal. Set it in a shell on the instance with the command in the [runbook](../../docs/runbook.md#setting-the-discord-webhook), then run `cd /opt/kalaguna && scripts/test-alert.sh`.
- **Grafana's password:** `kubectl get secret grafana-admin -n grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo`, on the instance.
- **Load tests and drills** run as on the laptop, from `/opt/kalaguna`. Their results are written there; copy out the ones to keep before destroying.

What to capture is the proof checklist in section 12 of [PROJECT_PLAN.md](../../PROJECT_PLAN.md#12-aws-proof-deployment).

## Running Terraform from a laptop

The same Terraform runs from a laptop, against the same state, with your own short-lived credentials:

```bash
terraform init -backend-config="bucket=kalaguna-tfstate-<account ID>"
terraform plan -out=kalaguna.tfplan
terraform apply kalaguna.tfplan
terraform destroy
```

In Windows PowerShell, put quotes around options that contain a dot or an `=` sign: `"-out=kalaguna.tfplan"`, `"-backend-config=bucket=..."`. Otherwise PowerShell splits them, and Terraform reports `Too many command line arguments`.

## Variables

| Variable | Default | Notes |
|---|---|---|
| `region` | `ap-south-1` | |
| `instance_type` | `t3a.xlarge` | 4 vCPUs and 16 GiB. The deploy role allows only `t3a.xlarge` and `t3.xlarge` |
| `root_volume_gb` | `50` | 30 to 100 |
| `lifetime_hours` | `8` | 1 to 8; hours after first boot before the instance terminates itself |
| `repo_url` | this repository | Must be public |
| `git_ref` | `develop` | Branch or tag to set up from. The workflow passes the branch it was started from |
| `api_allowed_cidrs` | `["0.0.0.0/0"]` | Who can reach port 80. Narrow it, for example to your own address as `x.x.x.x/32`, to test before opening it up |

Set them with `-var`, for example `terraform apply -var git_ref=v1.0.0`. `*.tfvars` files are ignored by Git.
