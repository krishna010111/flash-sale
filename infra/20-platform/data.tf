# The data box: Kafka + Postgres + Redis + kafka-ui on one t3.medium (the playground allows up to
# medium). Reached by the pods and Kong as data.flashsale.internal.
#
# Lab tradeoffs, worth saying out loud: one box is a single point of failure, its data dies with
# the lab, and the ports are open to the whole VPC rather than to specific security groups.

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_security_group" "data" {
  name        = "flashsale-data"
  description = "Kafka, Postgres, Redis from the VPC; kafka-ui from admin_cidr"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_ingress_rule" "data_from_vpc" {
  for_each = {
    kafka    = 9092
    postgres = 5432
    redis    = 6379
  }
  security_group_id = aws_security_group.data.id
  cidr_ipv4         = data.aws_vpc.default.cidr_block
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  description       = each.key
}

resource "aws_vpc_security_group_ingress_rule" "kafka_ui_from_admin" {
  count             = var.admin_cidr == "" ? 0 : 1
  security_group_id = aws_security_group.data.id
  cidr_ipv4         = var.admin_cidr
  ip_protocol       = "tcp"
  from_port         = 8080
  to_port           = 8080
  description       = "kafka-ui from your IP"
}

resource "aws_vpc_security_group_egress_rule" "data_all" {
  security_group_id = aws_security_group.data.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_instance" "data" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = "t3.medium"
  subnet_id                   = sort(data.aws_subnets.default.ids)[0]
  vpc_security_group_ids      = [aws_security_group.data.id]
  associate_public_ip_address = true # to pull images without a NAT gateway

  user_data = templatefile("${path.module}/data-box.sh.tftpl", {
    postgres_password = var.postgres_password
    shop_password     = var.shop_password
    schema_sql        = file("${path.module}/../postgres/schema.sql")
    seed_sql          = file("${path.module}/../postgres/seed.sql")
  })
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
  }

  tags = { Name = "flashsale-data" }
}
