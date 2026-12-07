resource "random_password" "database" {
  length           = 24
  special          = true
  override_special = "!-_=+"
}

# El secreto se guarda como STRING plano (no JSON): en la task definition se
# referencia directamente por ARN, sin sintaxis arn:key::
resource "aws_secretsmanager_secret" "database_password" {
  name                    = "${local.project_name}-database-password"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "database_password" {
  secret_id     = aws_secretsmanager_secret.database_password.id
  secret_string = random_password.database.result
}

resource "aws_db_subnet_group" "main" {
  name       = "${local.project_name}-db-subnets"
  subnet_ids = module.network.private_subnet_ids

  tags = {
    Name = "${local.project_name}-db-subnets"
  }
}

resource "aws_db_instance" "main" {
  identifier        = "${local.project_name}-postgres"
  engine            = "postgres"
  engine_version    = local.postgres_version
  instance_class    = "db.t3.micro"
  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true
  db_name           = "shlink"
  username          = local.db_user
  password          = random_password.database.result
  port              = 5432

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [module.network.database_security_group_id]

  publicly_accessible     = false
  multi_az                = false
  backup_retention_period = 1
  skip_final_snapshot     = true
  deletion_protection     = false

  tags = {
    Name = "${local.project_name}-postgres"
  }
}
