# infra/aws

Terraform for the AWS proof: the same k3d and OpenRiti setup as the laptop, on one EC2 instance, for one evening. [Decision 0005](../../docs/decisions/0005-ec2-and-k3d-for-the-aws-proof.md) explains why it is EC2 and not EKS. [Decision 0014](../../docs/decisions/0014-public-api-through-nginx-on-port-80.md) explains how the API is reached from outside.

The code is checked in CI (`terraform fmt`, `terraform validate`, ShellCheck). It has not been applied yet; that happens on the proof evening.

## What it creates

| Resource | Why |
|---|---|
| VPC `10.100.0.0/16` (clear of k3s's `10.42` and `10.43` ranges), one public subnet, an internet gateway and a route table | Its own network, so nothing else in the account is touched. No NAT gateway, load balancer or Elastic IP, which bill by the hour and keep billing when forgotten |
| The VPC's default security group, with its rules removed | Nothing uses it; this closes it |
| Security group `kalaguna-proof` | Inbound TCP 80 only, from `api_allowed_cidrs`. No SSH. All outbound |
| IAM role and instance profile | `AmazonSSMManagedInstanceCore` only: Session Manager shells and port forwarding, nothing else |
| EC2 `t3a.xlarge`, Ubuntu 24.04 LTS | 50 GB encrypted gp3 disk, deleted with the instance. No key pair. IMDSv2 only, with one network hop, so containers cannot reach the instance's credentials. CPU credits unlimited, so builds are not slowed down |

Every resource is tagged `Project=kalaguna`. The only things it looks up and does not own are the Ubuntu image and the zones that offer the instance type.

## What the instance does on first boot

1. **The self-destruct comes first** ([user-data.sh.tftpl](user-data.sh.tftpl)). It writes a deadline `lifetime_hours` from now (8 by default) and a systemd timer that checks it every minute, so a reboot does not reset it. A scheduled `shutdown` is a second guard. Powering off terminates the instance and deletes its disk, even if `terraform destroy` is never run.
2. It clones this repository at `git_ref` (`develop` by default) to `/opt/kalaguna` and runs [bootstrap.sh](bootstrap.sh), which:
   - installs Docker Engine from Docker's repository, plus jq and nginx
   - installs k3d 5.9.0, kubectl 1.36.8, Helm 3.22.2 and k6 2.4.0, the laptop's versions, each checked against its publisher's SHA-256
   - raises the inotify limit, as on the laptop
   - puts nginx on port 80, passing `/forecast-api-api/` to production only, with a limit of 20 requests a second per address
   - runs `scripts/setup.sh --install-openriti`, the same setup as the laptop

Everything is logged to `/var/log/kalaguna-setup.log`, which ends with `KALAGUNA SETUP FINISHED` or `KALAGUNA SETUP FAILED`. On the laptop, OpenRiti's install took about 11 minutes and the rest of the setup about 20.

## Cost

About $0.70 for a 6-hour evening, at most $1.40 with CPU credits; the budget is $5. Section 12 of [PROJECT_PLAN.md](../../PROJECT_PLAN.md#12-aws-proof-deployment) has the breakdown. If the instance ends itself, the VPC, security groups and IAM role stay until `terraform destroy` is run, but they cost nothing.

## Before the evening

On the laptop:

- Terraform 1.10 or newer (this was written with 1.15.8), the AWS CLI v2, and the AWS CLI's **Session Manager plugin**, which shells and port forwarding need.
- **Short-lived credentials only**, for example an IAM Identity Center (SSO) session: `aws sso login --profile <profile>`, then `export AWS_PROFILE=<profile>`. Check with `aws sts get-caller-identity`. Never put keys in a file in this repository.
- To make the cost check exact, activate `Project` as a cost allocation tag in the Billing console. It takes up to a day to show up.
- The instance clones from GitHub, so whatever it should run must be pushed to `git_ref` first.
- Stop the local cluster (`k3d cluster stop openchoreo`). Port forwarding uses the same local ports.

## Running it

From `infra/aws`:

```bash
terraform init
terraform apply          # shows the plan, then creates it all in about 2 minutes
terraform output         # instance ID, API URL, and the commands below
```

**Follow the setup.** Run the command that `terraform output -raw shell` prints. In that shell, run `sudo tail -f /var/log/kalaguna-setup.log` and wait for the last line.

**Then, in a shell on the instance, as root (`sudo -i`):**

- Set the Discord webhook with the command in the [runbook](../../docs/runbook.md#setting-the-discord-webhook). Setup skips it because it has no terminal. Then run `cd /opt/kalaguna && scripts/test-alert.sh`.
- Get Grafana's password: `kubectl get secret grafana-admin -n grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo`
- Load tests and drills run as on the laptop, from `/opt/kalaguna`: `scripts/load-test.sh steady`, `scripts/drill.sh slow-upstream`. Their results are written under `/opt/kalaguna`. Copy out the ones to keep before destroying, for example by printing them in the session.

**From the laptop:**

- The API: `curl "$(terraform output -raw api_url)"`, or open it in a browser. `http://<public IP>/` redirects to the list of districts.
- The portal, Grafana and Argo: run each command from `terraform output port_forwards` in its own terminal. Then open the same addresses as on the laptop: http://openchoreo.localhost:8080, http://grafana.openchoreo.localhost:11080 and http://localhost:10081.

What to capture is the proof checklist in section 12 of [PROJECT_PLAN.md](../../PROJECT_PLAN.md#12-aws-proof-deployment).

## Ending it

```bash
terraform destroy
```

A day later, check Cost Explorer filtered on `Project=kalaguna`.

## Variables

| Variable | Default | Notes |
|---|---|---|
| `region` | `ap-south-1` | |
| `instance_type` | `t3a.xlarge` | 4 vCPUs and 16 GiB |
| `root_volume_gb` | `50` | 30 to 100 |
| `lifetime_hours` | `8` | 1 to 8; hours after first boot before the instance terminates itself |
| `repo_url` | this repository | Must be public |
| `git_ref` | `develop` | Branch or tag to set up from |
| `api_allowed_cidrs` | `["0.0.0.0/0"]` | Who can reach port 80. Narrow it, for example to your own address as `x.x.x.x/32`, to test before opening it up |

Set them with `-var`, for example `terraform apply -var git_ref=v1.0.0`. `*.tfvars` files are ignored by Git.

State is local (`terraform.tfstate`, also ignored by Git). It is only needed until `terraform destroy`.
