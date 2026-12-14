# One VPC with one public subnet. No NAT gateway, load balancer or Elastic
# IP: those cost money by the hour and keep billing if forgotten.

# Zones in the region that offer the instance type. The subnet goes in the
# first of them, so the launch cannot fail because a zone lacks the type.
data "aws_ec2_instance_type_offerings" "zones" {
  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

# Not 10.42.0.0/16 or 10.43.0.0/16: k3s uses those for pods and services
# inside the cluster. An overlap would send traffic for the VPC, including
# its DNS server, into the pod network.
resource "aws_vpc" "proof" {
  cidr_block           = "10.100.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = local.name
  }
}

# Every VPC comes with a default security group that lets its members reach
# each other. Nothing uses it here; managing it removes its rules.
resource "aws_default_security_group" "unused" {
  vpc_id = aws_vpc.proof.id

  tags = {
    Name = "${local.name}-default-unused"
  }
}

resource "aws_internet_gateway" "proof" {
  vpc_id = aws_vpc.proof.id

  tags = {
    Name = local.name
  }
}

resource "aws_subnet" "public" {
  vpc_id            = aws_vpc.proof.id
  cidr_block        = "10.100.1.0/24"
  availability_zone = sort(data.aws_ec2_instance_type_offerings.zones.locations)[0]

  tags = {
    Name = "${local.name}-public"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.proof.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.proof.id
  }

  tags = {
    Name = "${local.name}-public"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Inbound: port 80 only, for the public API. There is no SSH rule; admin
# access goes through Systems Manager, which needs no inbound port.
resource "aws_security_group" "instance" {
  name        = local.name
  description = "Kalaguna proof: public API on port 80 only, no SSH"
  vpc_id      = aws_vpc.proof.id

  tags = {
    Name = local.name
  }
}

resource "aws_vpc_security_group_ingress_rule" "api" {
  for_each = toset(var.api_allowed_cidrs)

  security_group_id = aws_security_group.instance.id
  description       = "Public API: nginx in front of the production environment"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

# Outbound is open: the instance downloads OpenRiti, images and tools, calls
# Open-Meteo, posts alerts to Discord and talks to Systems Manager.
resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.instance.id
  description       = "All outbound"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
