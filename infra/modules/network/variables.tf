variable "project_name" {
  description = "Prefijo para nombrar los recursos."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR de la VPC."
  type        = string
}

variable "availability_zones" {
  description = "AZs de las subnets (el ALB exige al menos dos)."
  type        = list(string)
}

variable "public_subnet_cidrs" {
  description = "CIDRs de las subnets publicas (ALB), una por AZ."
  type        = list(string)
}

variable "private_subnet_cidrs" {
  description = "CIDRs de las subnets privadas (ECS, RDS, endpoints), una por AZ."
  type        = list(string)
}

variable "allowed_cidr" {
  description = "CIDR con acceso HTTP al ALB."
  type        = string
}
