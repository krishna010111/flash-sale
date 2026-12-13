# The two IAM roles EKS needs, named the way the playground expects: eksClusterRole and
# AmazonEKSNodeRole. Some lab accounts come with them, some don't.
#
# create_eks_roles decides. `make eks` sets it for you:
#   roles already in this Terraform state  -> true  (keep managing them)
#   roles exist in the account             -> false (use them)
#   neither                                -> true  (create them)
# Why not decide here with a data source? After the first apply the roles exist, a lookup would
# then say "pre-existing", and the next apply would DELETE the roles it created.

variable "create_eks_roles" {
  type    = bool
  default = true
}

locals {
  cluster_role_name   = "eksClusterRole"
  node_role_name      = "AmazonEKSNodeRole"
  create_cluster_role = var.create_eks_roles
  create_node_role    = var.create_eks_roles

  account_id       = data.aws_caller_identity.current.account_id
  cluster_role_arn = var.create_eks_roles ? aws_iam_role.cluster[0].arn : "arn:aws:iam::${local.account_id}:role/${local.cluster_role_name}"
  node_role_arn    = var.create_eks_roles ? aws_iam_role.node[0].arn : "arn:aws:iam::${local.account_id}:role/${local.node_role_name}"
  # Referencing the resource (not just the string) makes dependent resources wait for the role.
  node_role_ref = var.create_eks_roles ? aws_iam_role.node[0].name : local.node_role_name
}

# Cluster role: TRUST lets the EKS service assume it; PERMISSIONS let the control plane manage
# ENIs, security groups and load balancers in your VPC.
resource "aws_iam_role" "cluster" {
  count = local.create_cluster_role ? 1 : 0

  name = local.cluster_role_name
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "cluster" {
  count = local.create_cluster_role ? 1 : 0

  role       = aws_iam_role.cluster[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# Node role: TRUST lets EC2 instances assume it (through an instance profile, which the managed
# node group creates). PERMISSIONS: join the cluster, run the VPC CNI (pod IPs), pull from ECR.
resource "aws_iam_role" "node" {
  count = local.create_node_role ? 1 : 0

  name = local.node_role_name
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = local.create_node_role ? toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ]) : toset([])

  role       = aws_iam_role.node[0].name
  policy_arn = each.value
}

output "iam_roles" {
  description = "Which roles Terraform created vs found already in the account"
  value = {
    (local.cluster_role_name) = local.create_cluster_role ? "created by terraform" : "pre-existing"
    (local.node_role_name)    = local.create_node_role ? "created by terraform" : "pre-existing"
  }
}

# Session Manager on the EKS nodes: "Connect" in the EC2 console gives a shell without SSH keys
# or open ports. It's one of the five managed policies the playground lets you attach.
# The data box and Kong boxes (infra/20-platform, infra/40-edge) have NO instance profile: they need
# no AWS API calls, so they get no credentials. (The playground allows one instance profile, and
# sharing the node's would hand them the node's permissions for nothing.)
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = local.node_role_ref
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Pre-existing node roles may lack ECR read; without it pods sit in ImagePullBackOff.
# (When Terraform creates the role, the set above already attaches it.)
resource "aws_iam_role_policy_attachment" "ecr_read_existing_role" {
  count      = var.create_eks_roles ? 0 : 1
  role       = local.node_role_ref
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}
