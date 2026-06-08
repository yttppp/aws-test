terraform {
  required_version = ">= 1.14.5" # HashiCorp Terraform required (Critical Rule 11)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.82"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.17"
    }
  }
}
