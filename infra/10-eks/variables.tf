variable "region" {
  type    = string
  default = "us-east-1"
}

variable "cluster_name" {
  type    = string
  default = "flashsale"
}

variable "kubernetes_version" {
  description = "EKS Kubernetes minor version."
  type        = string
  default     = "1.36"
}

variable "availability_zones" {
  description = "AZs whose default-VPC subnets the cluster uses. us-east-1e is left out: EKS control planes are not offered there."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b", "us-east-1c"]
}

variable "public_access_cidrs" {
  description = "Who may reach the Kubernetes API. Set to [\"<your-ip>/32\"] to lock it down."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "node_count" {
  description = "Worker nodes (t3.medium). The playground allows at most 3 per node group; the vCPU budget allows 2."
  type        = number
  default     = 2

  validation {
    condition     = var.node_count >= 1 && var.node_count <= 3
    error_message = "The KodeKloud playground allows 1 to 3 nodes per node group."
  }
}
