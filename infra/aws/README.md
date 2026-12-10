# infra/aws

Terraform for a short proof deployment on AWS. Not written yet.

The same k3d and OpenRiti setup used locally will run on one EC2 instance in ap-south-1 (Mumbai) for a single evening. Proof is captured, then everything is destroyed. The design keeps the total cost under $5:

- one `t3a.xlarge` instance, instead of EKS, whose control plane alone costs $0.10 an hour
- no NAT gateways, load balancers or Elastic IPs, which keep billing when forgotten
- admin access through SSM Session Manager, so no SSH port is open
- the instance terminates itself after 8 hours, even if `terraform destroy` is never run
- every resource tagged `Project=kalaguna`, so the cost check afterwards is exact

Credentials are short-lived only. State files and variable files that could hold secrets are ignored by Git.
