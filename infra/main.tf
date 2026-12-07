data "aws_region" "current" {}

locals {
  project_name = "shlink"
  region       = data.aws_region.current.region

  # Base de datos. Mismo major que compose/docker-compose.yml (postgres:16.16);
  # con solo el major AWS elige la menor disponible.
  postgres_version = "16"
  db_user          = "shlinkadmin"

  # Alarmas
  alarm_period_seconds      = 300
  alarm_evaluation_periods  = 2
  alarm_datapoints_to_alarm = 2
  alarm_min_requests        = 10 # evita falsos positivos con trafico casi nulo
}

# Red: VPC, subnets, route tables, security groups y VPC endpoints (sin NAT).
module "network" {
  source = "./modules/network"

  project_name         = local.project_name
  vpc_cidr             = "10.0.0.0/16"
  availability_zones   = ["us-east-2a", "us-east-2b"]
  public_subnet_cidrs  = ["10.0.1.0/24", "10.0.2.0/24"]
  private_subnet_cidrs = ["10.0.11.0/24", "10.0.12.0/24"]
  allowed_cidr         = var.allowed_cidr
}

# Computo: ECR, ECS Fargate, ALB, IAM de las tasks, logs y API key.
module "compute" {
  source = "./modules/compute"

  project_name    = local.project_name
  container_image = var.container_image

  vpc_id                = module.network.vpc_id
  public_subnet_ids     = module.network.public_subnet_ids
  private_subnet_ids    = module.network.private_subnet_ids
  alb_security_group_id = module.network.alb_security_group_id
  app_security_group_id = module.network.app_security_group_id

  db_host                      = aws_db_instance.main.address
  db_port                      = aws_db_instance.main.port
  db_name                      = aws_db_instance.main.db_name
  db_user                      = local.db_user
  database_password_secret_arn = aws_secretsmanager_secret.database_password.arn
}
