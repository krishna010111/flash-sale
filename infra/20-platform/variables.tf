variable "region" {
  type    = string
  default = "us-east-1"
}

variable "cluster_name" {
  description = "Used to tag subnets for the cluster's load balancers."
  type        = string
  default     = "flashsale"
}

variable "zone_name" {
  type    = string
  default = "flashsale.internal"
}

variable "admin_cidr" {
  description = "Your public IP as x.x.x.x/32, allowed to open kafka-ui on the data box (port 8080). Empty = nobody from outside the VPC. `make platform` fills it in."
  type        = string
  default     = ""
}

variable "max_receive_count" {
  description = "Receives before SQS moves a message to its dead-letter queue."
  type        = number
  default     = 3
}

# Generated per lab by `make passwords` into .logs/ (gitignored) and passed in with -var.
# Letters and digits only: they go into shell commands and JDBC settings.
variable "postgres_password" {
  description = "Superuser password (used only by you, for psql and simulation 2's index)."
  type        = string
  sensitive   = true
}

variable "shop_password" {
  description = "Password of the 'shop' role the app uses."
  type        = string
  sensitive   = true
}
