# Layer 50: the shop's static site on S3 website hosting (HTTP only).
#
# Its own layer on purpose: the playground may refuse a public bucket policy. If this apply fails
# with AccessDenied, nothing else is affected: serve the shop with `ng serve` instead (the API
# calls go to the ALB either way).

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
    tags = { project = "flash-sale", layer = "50-ui" }
  }
}

variable "region" {
  type    = string
  default = "us-east-1"
}

data "aws_caller_identity" "me" {}

resource "aws_s3_bucket" "ui" {
  bucket        = "flash-shop-${data.aws_caller_identity.me.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_website_configuration" "ui" {
  bucket = aws_s3_bucket.ui.id
  index_document {
    suffix = "index.html"
  }
  # Deep links like /orders aren't files: hand them to index.html so Angular's router takes over.
  error_document {
    key = "index.html"
  }
}

# Website hosting needs anonymous reads. Block Public Access must be relaxed for THIS bucket.
resource "aws_s3_bucket_public_access_block" "ui" {
  bucket                  = aws_s3_bucket.ui.id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false
}

resource "aws_s3_bucket_policy" "ui" {
  bucket = aws_s3_bucket.ui.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PublicRead"
      Effect    = "Allow"
      Principal = "*"
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.ui.arn}/*"
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.ui]
}

output "bucket" {
  value = aws_s3_bucket.ui.bucket
}

output "website_url" {
  value = "http://${aws_s3_bucket_website_configuration.ui.website_endpoint}"
}
