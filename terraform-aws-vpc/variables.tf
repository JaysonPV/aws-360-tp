variable "aws-region" {
  type    = string
  default = "us-east-1"
}

variable "vpc_cidr" {
  type        = string
  default     = "172.20.0.0/16"
  description = "CIDR block for the VPC"
}

variable "vpc_name" {
  type        = string
  description = "Name of the VPC"
}

variable "azs" {
  type        = list(string)
  default     = ["a", "b"]
  description = "List of availability zones for the VPC. Warning : If you expand this list, do not change the order of the existing elements, as this will cause Terraform to destroy and recreate the subnets."
}
