
terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }

    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region = "us-east-2"

  default_tags {
    tags = {
      Project     = "Shlink-DevOps"
      Environment = "prod"
      Owner       = "DevOps-Bootcamp"
      ManagedBy   = "Terraform"
    }
  }
}
