output "cluster_name" {
  value = aws_eks_cluster.this.name
}

output "region" {
  value = var.region
}

output "kubernetes_version" {
  value = aws_eks_cluster.this.version
}

output "nodes_asg_name" {
  description = "If nodes never appear: aws autoscaling describe-scaling-activities --auto-scaling-group-name <this>"
  value       = aws_autoscaling_group.nodes.name
}

output "node_ami" {
  value = "${data.aws_ami.eks_node.name} (${data.aws_ami.eks_node.id})"
}

output "cluster_security_group_id" {
  value = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}

output "update_kubeconfig" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${aws_eks_cluster.this.name}"
}
