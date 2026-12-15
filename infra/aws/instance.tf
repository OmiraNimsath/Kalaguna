# Ubuntu 24.04 LTS, from Canonical's own account.
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

resource "aws_instance" "proof" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.instance.id]
  associate_public_ip_address = true
  iam_instance_profile        = aws_iam_instance_profile.instance.name

  # No key pair: there is no SSH. Admin access is through Systems Manager.

  # Powering off from inside terminates the instance. The self-destruct
  # timer in the user data relies on this.
  instance_initiated_shutdown_behavior = "terminate"

  # Builds run above the CPU baseline. Unlimited mode bills the extra
  # (counted in the cost estimate in PROJECT_PLAN.md) instead of slowing
  # the instance down.
  credit_specification {
    cpu_credits = "unlimited"
  }

  # IMDSv2 only, and one network hop, so containers on the instance cannot
  # reach its credentials.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true

    tags = merge(local.tags, {
      Name = local.name
    })
  }

  # Sets the self-destruct first, then clones the repository and runs
  # infra/aws/bootstrap.sh. It runs only on first boot, so a change to it
  # replaces the instance.
  user_data = templatefile("${path.module}/user-data.sh.tftpl", {
    lifetime_hours = var.lifetime_hours
    repo_url       = var.repo_url
    git_ref        = var.git_ref
  })
  user_data_replace_on_change = true

  tags = {
    Name = local.name
  }

  lifecycle {
    # Canonical publishes new images often. A new one must not replace an
    # instance that is in the middle of the evening.
    ignore_changes = [ami]
  }

  # The first thing the instance does is download packages, so its route to
  # the internet must exist before it boots.
  depends_on = [
    aws_route_table_association.public,
    aws_iam_role_policy_attachment.ssm,
  ]
}
