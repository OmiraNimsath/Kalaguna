# 0005. EC2 and k3d for the AWS proof, not EKS

- Date: 2026-12-11
- Status: accepted

## Context

The project runs on a laptop, and one evening on AWS shows it also runs in the cloud. The budget is $5 in total, and nothing may keep billing afterwards.

## Decision

Run the same k3d setup on one EC2 instance (`t3a.xlarge` in ap-south-1), created and destroyed with Terraform. Admin access goes through Systems Manager port forwarding, with no SSH. The instance terminates itself after 8 hours even if `terraform destroy` is forgotten.

## Consequences

- The cloud run uses exactly the scripts the laptop uses, so it tests them too.
- Expected cost for a 6-hour evening is about $0.70, at most $1.40.
- EKS would cost $0.10 an hour for the control plane alone, plus load balancers and a storage driver, and would need a different setup from the local one.
- It is not a production-grade AWS deployment: one instance, one availability zone, no managed Kubernetes. It is a proof, and is described as one.
