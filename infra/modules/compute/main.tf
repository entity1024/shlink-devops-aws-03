data "aws_region" "current" {}

locals {
  image_uri = "${aws_ecr_repository.shlink.repository_url}:${var.container_image}"
}

# ---------------------------------------------------------------- ECR
resource "aws_ecr_repository" "shlink" {
  name = "${var.project_name}-shlink"
  # IMMUTABLE: un tag no se puede sobrescribir, por eso hay que usar siempre tags
  # versionados (ej. 5.1.9, 5.1.9-1) y NUNCA "latest". Para re-subir la misma
  # version hay que cambiar de tag.
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = "${var.project_name}-ecr"
  }
}

resource "aws_ecr_lifecycle_policy" "shlink" {
  repository = aws_ecr_repository.shlink.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Conservar solo las 10 imagenes mas recientes"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}

# ---------------------------------------------------------------- Logs
resource "aws_cloudwatch_log_group" "shlink" {
  name              = "/ecs/${var.project_name}-shlink"
  retention_in_days = 7

  tags = {
    Name = "${var.project_name}-logs"
  }
}

# ---------------------------------------------------------------- Secreto API key
resource "random_password" "initial_api_key" {
  length  = 40
  special = false
}

resource "aws_secretsmanager_secret" "initial_api_key" {
  name                    = "${var.project_name}-initial-api-key"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "initial_api_key" {
  secret_id     = aws_secretsmanager_secret.initial_api_key.id
  secret_string = random_password.initial_api_key.result
}

# ---------------------------------------------------------------- IAM
data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "${var.project_name}-ecs-execution-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secrets" {
  name = "${var.project_name}-read-secrets"
  role = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["secretsmanager:GetSecretValue"]
      Resource = [
        var.database_password_secret_arn,
        aws_secretsmanager_secret.initial_api_key.arn,
      ]
    }]
  })
}

# Task role vacio: Shlink no llama a ninguna API de AWS.
resource "aws_iam_role" "task" {
  name               = "${var.project_name}-ecs-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

# ---------------------------------------------------------------- ECS
resource "aws_ecs_cluster" "main" {
  name = "${var.project_name}-cluster"

  tags = {
    Name = "${var.project_name}-cluster"
  }
}

resource "aws_ecs_task_definition" "shlink" {
  family                   = "${var.project_name}-shlink"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 1024
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  # Debe coincidir con la arquitectura con la que se construyo la imagen
  # (build en PC x86_64 -> X86_64; en Apple Silicon/ARM construir con
  # --platform linux/amd64 o cambiar a ARM64).
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "shlink"
    image     = local.image_uri
    essential = true

    portMappings = [{
      containerPort = 8080
      protocol      = "tcp"
    }]

    environment = [
      { name = "DEFAULT_DOMAIN", value = aws_lb.main.dns_name },
      { name = "IS_HTTPS_ENABLED", value = "false" },
      { name = "DB_DRIVER", value = "postgres" },
      { name = "DB_HOST", value = var.db_host },
      { name = "DB_PORT", value = tostring(var.db_port) },
      { name = "DB_NAME", value = var.db_name },
      { name = "DB_USER", value = var.db_user },
    ]

    # Ambos secretos son STRING plano -> valueFrom es el ARN directo.
    secrets = [
      { name = "DB_PASSWORD", valueFrom = var.database_password_secret_arn },
      { name = "INITIAL_API_KEY", valueFrom = aws_secretsmanager_secret.initial_api_key.arn },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.shlink.name
        "awslogs-region"        = data.aws_region.current.region
        "awslogs-stream-prefix" = "shlink"
      }
    }
  }])

  tags = {
    Name = "${var.project_name}-task"
  }
}

resource "aws_ecs_service" "shlink" {
  name            = "${var.project_name}-service"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.shlink.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  health_check_grace_period_seconds = 240

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [var.app_security_group_id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.shlink.arn
    container_name   = "shlink"
    container_port   = 8080
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  depends_on = [
    aws_lb_listener.http,
    aws_iam_role_policy.execution_secrets,
    aws_iam_role_policy_attachment.execution,
    aws_secretsmanager_secret_version.initial_api_key,
  ]
}

# ---------------------------------------------------------------- ALB
resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [var.alb_security_group_id]
  subnets            = var.public_subnet_ids

  tags = {
    Name = "${var.project_name}-alb"
  }
}

resource "aws_lb_target_group" "shlink" {
  name                 = "${var.project_name}-tg"
  port                 = 8080
  protocol             = "HTTP"
  vpc_id               = var.vpc_id
  target_type          = "ip"
  deregistration_delay = 30

  health_check {
    enabled             = true
    path                = "/rest/health"
    port                = "8080"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name = "${var.project_name}-tg"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.shlink.arn
  }
}
