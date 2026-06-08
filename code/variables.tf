variable "cluster_name" {
  description = "Name of the EKS cluster"
  type        = string
  default     = "financial-services-eks-platform"
}

variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-southeast-1"
}

variable "vpc_cidr" {
  description = "VPC CIDR block"
  type        = string
  default     = "10.100.0.0/16"
}

variable "tags" {
  description = "Tags to apply to all resources"
  type        = map(string)
  default = {
    Environment = "production"
    Project     = "financial-services-eks-platform"
    ManagedBy   = "terraform"
    Compliance  = "PCI-DSS,SOC2,ISO27001"
  }
}
