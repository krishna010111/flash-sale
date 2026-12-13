# Default VPC (the playground keeps it), a private DNS zone, and subnet tags.

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  # us-east-1e has no t3 instances ("not supported in us-east-1e"); same AZs as infra/10-eks.
  filter {
    name   = "availability-zone"
    values = ["us-east-1a", "us-east-1b", "us-east-1c"]
  }
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# Names that stay the same every lab, so configs never need IPs:
#   data.flashsale.internal  the Kafka + Postgres + Redis box (A record, below)
#   api.flashsale.internal   order-api's internal NLB (CNAME, made by `make edge` once it exists)
resource "aws_route53_zone" "internal" {
  name = var.zone_name
  vpc {
    vpc_id = data.aws_vpc.default.id
  }
  force_destroy = true
}

resource "aws_route53_record" "data" {
  zone_id = aws_route53_zone.internal.zone_id
  name    = "data.${var.zone_name}"
  type    = "A"
  ttl     = 60
  records = [aws_instance.data.private_ip]
}

# EKS's cloud controller only puts an INTERNAL load balancer in subnets tagged for it.
resource "aws_ec2_tag" "internal_elb" {
  for_each    = toset(data.aws_subnets.default.ids)
  resource_id = each.value
  key         = "kubernetes.io/role/internal-elb"
  value       = "1"
}
