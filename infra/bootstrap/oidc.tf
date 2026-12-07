# =============================================================================
# OIDC GitHub Actions -> AWS (sin access keys)
#
# IMPORTANTE - APPLY MANUAL: estos recursos viven en el stack "bootstrap", que
# el pipeline NUNCA aplica (seria el huevo y la gallina: el pipeline necesita
# estos roles para autenticarse). Hay que aplicarlos UNA VEZ a mano, con
# credenciales de administrador locales:
#
#   cd infra/bootstrap
#   terraform init
#   terraform plan
#   terraform apply
#
# Despues copiar los outputs a variables de repositorio de GitHub:
#   github_plan_role_arn   -> vars.AWS_PLAN_ROLE_ARN
#   github_deploy_role_arn -> vars.AWS_DEPLOY_ROLE_ARN
#
# Si cambias esta politica, hay que volver a aplicar el bootstrap a mano.
# =============================================================================

variable "github_repository" {
  description = "Repositorio GitHub (owner/nombre) autorizado a asumir los roles OIDC."
  type        = string
  default     = "entity1024/shlink-devops-aws-03"
}

# Con "immutable subject" activado en el repo, GitHub emite el sub con los IDs
# numericos de owner y repo (no cambian si el repo se renombra). Obtenerlo con:
#   gh api repos/<owner>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix
variable "github_immutable_sub_prefix" {
  description = "Prefijo del claim sub con IDs inmutables (repo:<owner>@<owner_id>/<repo>@<repo_id>)."
  type        = string
  default     = "repo:entity1024@62966481/shlink-devops-aws-03@1487098450"
}

variable "project_prefix" {
  description = "Prefijo de nombres de recursos del stack envs/prod (project_name del modulo)."
  type        = string
  default     = "shlink"
}

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = "us-east-2"
  prefix     = var.project_prefix

  state_bucket_arn = aws_s3_bucket.terraform_state.arn
  # Key del state de envs/prod (ver infra/envs/prod/backend.tf). Con
  # use_lockfile = true Terraform crea/borra "<key>.tflock" en el mismo bucket.
  prod_state_key_arn = "${local.state_bucket_arn}/prod/terraform.tfstate"
  prod_lock_key_arn  = "${local.state_bucket_arn}/prod/terraform.tfstate.tflock"

  oidc_url = "token.actions.githubusercontent.com"

  # Prefijos aceptados del claim sub: con IDs inmutables y clasico (owner/repo).
  github_sub_prefixes = [
    var.github_immutable_sub_prefix,
    "repo:${var.github_repository}",
  ]

  # Solo los 2 roles de ECS. NO usar "role/shlink-*": incluiria los roles de
  # GitHub (shlink-github-*) y el pipeline podria darse permisos de admin.
  ecs_role_arns = [
    "arn:aws:iam::${local.account_id}:role/${local.prefix}-ecs-execution-role",
    "arn:aws:iam::${local.account_id}:role/${local.prefix}-ecs-task-role",
  ]
}

# ---------------------------------------------------------------- Proveedor OIDC
# thumbprint_list se omite a proposito: AWS valida el certificado de GitHub con
# su propia libreria de CAs raiz (ya no hace falta fijar el thumbprint).
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_url}"
  client_id_list = ["sts.amazonaws.com"]

  tags = {
    Name = "github-actions-oidc"
  }
}

# ---------------------------------------------------------------- Rol PLAN (solo lectura)
data "aws_iam_policy_document" "plan_trust" {
  statement {
    sid     = "GithubPullRequestOnly"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Solo jobs disparados por pull_request de ESTE repo (sin environment).
    # Los PR desde forks no reciben token OIDC, asi que quedan fuera.
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:sub"
      values   = [for p in local.github_sub_prefixes : "${p}:pull_request"]
    }
  }
}

resource "aws_iam_role" "github_plan" {
  name                 = "${local.prefix}-github-plan-role"
  description          = "GitHub Actions (pull_request): terraform plan de solo lectura"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "plan_readonly" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [local.state_bucket_arn]
  }

  statement {
    sid       = "StateRead"
    actions   = ["s3:GetObject"]
    resources = [local.prod_state_key_arn]
  }

  # terraform plan con use_lockfile toma el lock escribiendo el objeto
  # .tflock: sin PutObject/DeleteObject sobre ESE objeto el plan falla.
  # No permite escribir el state en si (prod/terraform.tfstate).
  statement {
    sid       = "StateLockFile"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [local.prod_lock_key_arn]
  }

  # ReadOnlyAccess NO incluye secretsmanager:GetSecretValue, pero el refresh de
  # aws_secretsmanager_secret_version lo necesita. Tradeoff aceptado: el state
  # ya contiene esos mismos valores (random_password) y el rol puede leerlo, asi
  # que no se amplia la exposicion real. En produccion: marcar los secretos con
  # ephemeral/write-only o gestionarlos fuera de Terraform y quitar este permiso.
  statement {
    sid       = "RefreshSecretVersions"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:${local.region}:${local.account_id}:secret:${local.prefix}-*"]
  }
}

resource "aws_iam_policy" "plan_state" {
  name        = "${local.prefix}-github-plan-state"
  description = "Acceso al state de envs/prod para terraform plan (lock file incluido)"
  policy      = data.aws_iam_policy_document.plan_state.json
}

resource "aws_iam_role_policy_attachment" "plan_state" {
  role       = aws_iam_role.github_plan.name
  policy_arn = aws_iam_policy.plan_state.arn
}

# ---------------------------------------------------------------- Rol DEPLOY
data "aws_iam_policy_document" "deploy_trust" {
  statement {
    sid     = "GithubEnvironmentProduction"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Solo jobs que declaran `environment: production` en ESTE repo.
    # Restriccion a la rama main: se aplica en GitHub (Settings > Environments >
    # production > Deployment branches = main). No se duplica aqui con una
    # condicion sobre el claim "ref" porque no hay garantia de que IAM lo
    # soporte como clave de condicion para GitHub (fallaria cerrado). Ver
    # informe/README.
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_url}:sub"
      values   = [for p in local.github_sub_prefixes : "${p}:environment:production"]
    }
  }
}

resource "aws_iam_role" "github_deploy" {
  name                 = "${local.prefix}-github-deploy-role"
  description          = "GitHub Actions (environment production): apply/destroy de envs/prod y push a ECR"
  assume_role_policy   = data.aws_iam_policy_document.deploy_trust.json
  max_session_duration = 3600
}

# --- Politica 1/3: estado S3 -------------------------------------------------
data "aws_iam_policy_document" "deploy_state" {
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [local.state_bucket_arn]
  }

  # Lectura/escritura SOLO del state y lock de envs/prod. No toca
  # bootstrap/terraform.tfstate (el pipeline no gestiona el bootstrap).
  statement {
    sid       = "StateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [local.prod_state_key_arn, local.prod_lock_key_arn]
  }
}

resource "aws_iam_policy" "deploy_state" {
  name        = "${local.prefix}-github-deploy-state"
  description = "State de envs/prod en S3"
  policy      = data.aws_iam_policy_document.deploy_state.json
}

# --- Politica 2/3: red, balanceador, contenedores ---------------------------
data "aws_iam_policy_document" "deploy_compute" {
  # PRAGMATISMO: EC2/VPC no admite restringir por nombre en la mayoria de
  # acciones de creacion (los IDs no existen antes de crear). Se acota por
  # servicio y por region. En produccion: separar el stack de red a otro rol,
  # exigir tag de request (aws:RequestTag/Project) y ec2:ResourceTag en
  # modificaciones/borrados, y usar permissions boundary.
  statement {
    sid       = "Ec2VpcRegionScoped"
    actions   = ["ec2:*"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [local.region]
    }
  }

  statement {
    sid       = "ElbDescribe"
    actions   = ["elasticloadbalancing:Describe*"]
    resources = ["*"]
  }

  # Escrituras acotadas por prefijo de nombre (<prefix>-alb, <prefix>-tg).
  statement {
    sid     = "ElbWritePrefixed"
    actions = ["elasticloadbalancing:*"]
    resources = [
      "arn:aws:elasticloadbalancing:${local.region}:${local.account_id}:loadbalancer/app/${local.prefix}-*/*",
      "arn:aws:elasticloadbalancing:${local.region}:${local.account_id}:targetgroup/${local.prefix}-*/*",
      "arn:aws:elasticloadbalancing:${local.region}:${local.account_id}:listener/app/${local.prefix}-*/*/*",
      "arn:aws:elasticloadbalancing:${local.region}:${local.account_id}:listener-rule/app/${local.prefix}-*/*/*/*",
    ]
  }

  # Service-linked roles que AWS crea la primera vez que se usa ECS/ALB/RDS en
  # la cuenta. Acotado por servicio, no por rol arbitrario.
  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/aws-service-role/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "ecs.amazonaws.com",
        "elasticloadbalancing.amazonaws.com",
        "rds.amazonaws.com",
      ]
    }
  }

  # Las acciones de task definition NO admiten restriccion por recurso en
  # Register/Deregister/Describe/List (limitacion de AWS), por eso "*".
  statement {
    sid = "EcsTaskDefinitions"
    actions = [
      "ecs:RegisterTaskDefinition",
      "ecs:DeregisterTaskDefinition",
      "ecs:DescribeTaskDefinition",
      "ecs:ListTaskDefinitions",
      "ecs:DeleteTaskDefinitions",
      "ecs:TagResource",
    ]
    resources = ["*"]
  }

  statement {
    sid     = "EcsClusterAndService"
    actions = ["ecs:*"]
    resources = [
      "arn:aws:ecs:${local.region}:${local.account_id}:cluster/${local.prefix}-*",
      "arn:aws:ecs:${local.region}:${local.account_id}:service/${local.prefix}-*/*",
      "arn:aws:ecs:${local.region}:${local.account_id}:task/${local.prefix}-*/*",
      "arn:aws:ecs:${local.region}:${local.account_id}:task-definition/${local.prefix}-*:*",
    ]
  }

  # Tambien cubre la verificacion post-apply de ci-cd.yaml (ecs:DescribeServices,
  # ecs:ListTasks, ecs:DescribeTasks; y elasticloadbalancing:DescribeTargetHealth
  # / DescribeTargetGroups via "ElbDescribe"). Varias de estas acciones
  # Describe/List no admiten restriccion por recurso, por eso "*".
  statement {
    sid       = "EcsDescribeList"
    actions   = ["ecs:Describe*", "ecs:List*"]
    resources = ["*"]
  }

  statement {
    sid       = "EcrAuthToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  # Gestion del repo y push de imagenes (paso de replicacion del pipeline).
  statement {
    sid       = "EcrRepositoryPrefixed"
    actions   = ["ecr:*"]
    resources = ["arn:aws:ecr:${local.region}:${local.account_id}:repository/${local.prefix}-*"]
  }
}

resource "aws_iam_policy" "deploy_compute" {
  name        = "${local.prefix}-github-deploy-compute"
  description = "EC2/VPC, ELB, ECS y ECR del stack envs/prod"
  policy      = data.aws_iam_policy_document.deploy_compute.json
}

# --- Politica 3/3: datos, IAM acotado, secretos, logs, observabilidad -------
data "aws_iam_policy_document" "deploy_data" {
  statement {
    sid       = "RdsDescribe"
    actions   = ["rds:Describe*", "rds:ListTagsForResource"]
    resources = ["*"]
  }

  statement {
    sid     = "RdsWritePrefixed"
    actions = ["rds:*"]
    resources = [
      "arn:aws:rds:${local.region}:${local.account_id}:db:${local.prefix}-*",
      "arn:aws:rds:${local.region}:${local.account_id}:subgrp:${local.prefix}-*",
      # Parameter/option groups por defecto (default.postgres16, default:postgres-16)
      # que CreateDBInstance referencia aunque no se creen aqui.
      "arn:aws:rds:${local.region}:${local.account_id}:pg:*",
      "arn:aws:rds:${local.region}:${local.account_id}:og:*",
      "arn:aws:rds:${local.region}:${local.account_id}:secgrp:*",
    ]
  }

  # IAM limitado a los roles del proyecto (execution y task de ECS).
  statement {
    sid = "IamProjectRoles"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:PutRolePolicy",
      "iam:GetRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListRoleTags",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
    ]
    resources = local.ecs_role_arns
  }

  # Attach/Detach solo de la politica gestionada que usa el stack: evita que el
  # pipeline se asigne AdministratorAccess a un rol del proyecto (escalada).
  statement {
    sid       = "IamAttachOnlyEcsExecutionPolicy"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = local.ecs_role_arns

    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = ["arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"]
    }
  }

  statement {
    sid       = "IamPassRoleToEcsTasksOnly"
    actions   = ["iam:PassRole"]
    resources = local.ecs_role_arns

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  # Lectura de la politica gestionada (terraform refresh del attachment).
  statement {
    sid       = "IamReadManagedPolicy"
    actions   = ["iam:GetPolicy", "iam:GetPolicyVersion"]
    resources = ["arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"]
  }

  statement {
    sid       = "SecretsManagerPrefixed"
    actions   = ["secretsmanager:*"]
    resources = ["arn:aws:secretsmanager:${local.region}:${local.account_id}:secret:${local.prefix}-*"]
  }

  statement {
    sid       = "SecretsManagerList"
    actions   = ["secretsmanager:ListSecrets", "secretsmanager:GetRandomPassword"]
    resources = ["*"]
  }

  statement {
    sid       = "LogsDescribe"
    actions   = ["logs:DescribeLogGroups", "logs:ListTagsForResource"]
    resources = ["*"]
  }

  # Consultas guardadas de Logs Insights (modulo observability).
  statement {
    sid = "LogsQueryDefinitions"
    actions = [
      "logs:PutQueryDefinition",
      "logs:DeleteQueryDefinition",
      "logs:DescribeQueryDefinitions",
    ]
    resources = ["*"]
  }

  # Log groups del proyecto (/ecs/<prefix>-*) y los que cree la capa de
  # observabilidad con el prefijo del proyecto (/<algo>/<prefix>-*).
  statement {
    sid     = "LogsPrefixed"
    actions = ["logs:*"]
    resources = [
      "arn:aws:logs:${local.region}:${local.account_id}:log-group:/ecs/${local.prefix}-*",
      "arn:aws:logs:${local.region}:${local.account_id}:log-group:/ecs/${local.prefix}-*:*",
      "arn:aws:logs:${local.region}:${local.account_id}:log-group:/${local.prefix}/*",
      "arn:aws:logs:${local.region}:${local.account_id}:log-group:/${local.prefix}/*:*",
    ]
  }

  # SSM: parametros publicos de AWS (AMIs, etc.) y los del proyecto.
  statement {
    sid     = "SsmParameters"
    actions = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    resources = [
      "arn:aws:ssm:${local.region}::parameter/aws/service/*",
      "arn:aws:ssm:${local.region}:${local.account_id}:parameter/${local.prefix}/*",
    ]
  }

  # Observabilidad (alarmas, dashboards, SNS) con prefijo del proyecto. Se
  # incluye de forma anticipada porque otro trabajo agrega observabilidad a
  # envs/prod: REVISAR al terminar y recortar a lo realmente usado.
  statement {
    sid     = "CloudWatchPrefixed"
    actions = ["cloudwatch:*"]
    resources = [
      "arn:aws:cloudwatch:${local.region}:${local.account_id}:alarm:${local.prefix}-*",
      "arn:aws:cloudwatch::${local.account_id}:dashboard/${local.prefix}-*",
    ]
  }

  statement {
    sid       = "CloudWatchDescribe"
    actions   = ["cloudwatch:DescribeAlarms", "cloudwatch:ListDashboards", "cloudwatch:ListTagsForResource"]
    resources = ["*"]
  }

  statement {
    sid       = "SnsPrefixed"
    actions   = ["sns:*"]
    resources = ["arn:aws:sns:${local.region}:${local.account_id}:${local.prefix}-*"]
  }

  # Verificacion de recursos huerfanos tras destroy (workflow destruir.yaml).
  statement {
    sid       = "TaggingRead"
    actions   = ["tag:GetResources"]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "deploy_data" {
  name        = "${local.prefix}-github-deploy-data"
  description = "RDS, IAM acotado, Secrets Manager, Logs, SSM y observabilidad"
  policy      = data.aws_iam_policy_document.deploy_data.json
}

resource "aws_iam_role_policy_attachment" "deploy_state" {
  role       = aws_iam_role.github_deploy.name
  policy_arn = aws_iam_policy.deploy_state.arn
}

resource "aws_iam_role_policy_attachment" "deploy_compute" {
  role       = aws_iam_role.github_deploy.name
  policy_arn = aws_iam_policy.deploy_compute.arn
}

resource "aws_iam_role_policy_attachment" "deploy_data" {
  role       = aws_iam_role.github_deploy.name
  policy_arn = aws_iam_policy.deploy_data.arn
}

# ---------------------------------------------------------------- Outputs
output "github_plan_role_arn" {
  description = "ARN del rol de solo lectura (terraform plan en PR) -> vars.AWS_PLAN_ROLE_ARN"
  value       = aws_iam_role.github_plan.arn
}

output "github_deploy_role_arn" {
  description = "ARN del rol de despliegue (environment production) -> vars.AWS_DEPLOY_ROLE_ARN"
  value       = aws_iam_role.github_deploy.arn
}

output "github_oidc_provider_arn" {
  description = "ARN del proveedor OIDC de GitHub Actions"
  value       = aws_iam_openid_connect_provider.github.arn
}
