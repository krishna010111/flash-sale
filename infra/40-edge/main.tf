# Layer 40: the public edge.
#
#   internet --80--> ALB --8000--> 3 x Kong (t2.small, DB-less) --> api.flashsale.internal:80
#                                     |                              (order-api's internal NLB)
#                                     +--> data.flashsale.internal:6379 (Redis: shared rate-limit counters)
#
# kong.yml is rendered by scripts/render-kong.py (Cognito's key, order-api's key, CORS origins)
# and baked into each instance's user data. Changing it REPLACES the three instances (~2 min of
# 502s while they come back): simple and repeatable. Not create_before_destroy: 3 extra t2.small
# would break the playground's 10-vCPU cap.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.73"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { project = "flash-sale", layer = "40-edge" }
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "kong_config_file" {
  description = "Rendered declarative config (make kong writes kong/kong.yml)."
  type        = string
  default     = "../../kong/kong.yml"
}

variable "kong_count" {
  description = "Kong nodes behind the ALB. 3 shows rate-limit drift with policy: local."
  type        = number
  default     = 3
}

variable "zone_id" {
  description = "Private zone flashsale.internal (from infra/20-platform)."
  type        = string
}

variable "api_lb_hostname" {
  description = "order-api's internal NLB hostname (kubectl get svc -n api order-api). Empty = no CNAME yet."
  type        = string
  default     = ""
}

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

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# ---- DNS: a fixed name for order-api, so kong.yml never needs to change when the NLB does ----

resource "aws_route53_record" "api" {
  count   = var.api_lb_hostname == "" ? 0 : 1
  zone_id = var.zone_id
  name    = "api.flashsale.internal"
  type    = "CNAME"
  ttl     = 60
  records = [var.api_lb_hostname]
}

# ---- Security groups: internet -> ALB -> Kong only ----

resource "aws_security_group" "alb" {
  name        = "flashsale-alb"
  description = "Public HTTP"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "alb_all" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = data.aws_vpc.default.cidr_block
  ip_protocol       = "-1"
}

resource "aws_security_group" "kong" {
  name        = "flashsale-kong"
  description = "Kong proxy and status, from the ALB only"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_ingress_rule" "kong_from_alb" {
  for_each = {
    proxy  = 8000
    status = 8100
  }
  security_group_id            = aws_security_group.kong.id
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  description                  = each.key
}

resource "aws_vpc_security_group_egress_rule" "kong_all" {
  security_group_id = aws_security_group.kong.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# ---- Kong nodes ----

resource "aws_instance" "kong" {
  count                       = var.kong_count
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = "t2.small"
  subnet_id                   = element(sort(data.aws_subnets.default.ids), count.index)
  vpc_security_group_ids      = [aws_security_group.kong.id]
  associate_public_ip_address = true # to pull the Kong image without a NAT gateway

  user_data = templatefile("${path.module}/kong.sh.tftpl", {
    kong_config = file(var.kong_config_file)
    vpc_cidr    = data.aws_vpc.default.cidr_block
  })
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = { Name = "flashsale-kong-${count.index + 1}" }
}

# ---- ALB ----

resource "aws_lb" "public" {
  name               = "flashsale-public"
  load_balancer_type = "application"
  subnets            = data.aws_subnets.default.ids
  security_groups    = [aws_security_group.alb.id]
}

resource "aws_lb_target_group" "kong" {
  name                 = "flashsale-kong"
  port                 = 8000
  protocol             = "HTTP"
  vpc_id               = data.aws_vpc.default.id
  deregistration_delay = 10 # Kong holds no sessions: drain fast

  health_check {
    port                = "8100" # Kong's status listener, not the proxy
    path                = "/status"
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 2
    timeout             = 5
  }
}

resource "aws_lb_target_group_attachment" "kong" {
  count            = var.kong_count
  target_group_arn = aws_lb_target_group.kong.arn
  target_id        = aws_instance.kong[count.index].id
  port             = 8000
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.public.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.kong.arn
  }
}

output "alb_url" {
  value = "http://${aws_lb.public.dns_name}"
}

output "kong_instance_ids" {
  value = aws_instance.kong[*].id
}
