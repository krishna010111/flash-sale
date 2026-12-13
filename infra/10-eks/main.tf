# Layer 10: the EKS cluster. Its nodes are in nodes.tf (a self-managed Auto Scaling group, because
# the KodeKloud playground does not allow eks:CreateNodegroup), its IAM roles in iam.tf.
#
#   nodes ASG: 2 x t3.medium. All app pods, KEDA and metrics-server share them.
#
# Networking: the default VPC's public subnets. Nodes get public IPs, so they can pull images
# and reach AWS APIs without a NAT gateway. Fine for a throwaway lab; in a real account nodes go
# in private subnets (your own VPC from Day 4-5 of the plan).

data "aws_caller_identity" "current" {}

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "availability-zone"
    values = var.availability_zones
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

resource "aws_eks_cluster" "this" {
  name     = var.cluster_name
  version  = var.kubernetes_version
  role_arn = local.cluster_role_arn

  vpc_config {
    subnet_ids              = data.aws_subnets.default.ids
    endpoint_public_access  = true
    endpoint_private_access = true
    public_access_cidrs     = var.public_access_cidrs
  }

  # Access entries (the EKS API), not the old aws-auth ConfigMap. Whoever runs terraform apply
  # becomes cluster admin, which is what lets scripts/deploy.sh run kubectl/helm right after.
  # Policies must be attached before EKS uses the role, or cluster creation fails / hangs.
  depends_on = [aws_iam_role_policy_attachment.cluster]

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = true
  }
}

# Kong runs on EC2, outside the cluster, and reaches order-api through an INTERNAL Network Load
# Balancer. That NLB keeps the client's IP, so the nodes see Kong's address, not the NLB's: the
# NodePort range must be open to the VPC on the cluster security group (which every node has).
# Forgetting this rule shows up as "unhealthy targets", not as a clear error.
resource "aws_vpc_security_group_ingress_rule" "nodeports_from_vpc" {
  security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
  cidr_ipv4         = data.aws_vpc.default.cidr_block
  ip_protocol       = "tcp"
  from_port         = 30000
  to_port           = 32767
  description       = "Kong and NLB health checks to NodePorts"
}
