variable "aws-region" {
  type    = string
  default = "us-east-1"
}

variable "vpc_name" {
  type        = string
  description = "Name of the VPC created by terraform-aws-vpc"
}

variable "app_name" {
  type        = string
  default     = "restaurant"
  description = "Prefix of every ALB / ASG resource name"
}
