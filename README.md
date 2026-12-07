# Shlink en AWS: proyecto final DevOps & Cloud Computing

Operación en producción del acortador de URLs **Shlink** sobre AWS (ECS Fargate + ALB + RDS PostgreSQL), con infraestructura como código (Terraform), pipeline CI/CD en GitHub Actions con OIDC (sin access keys) y observabilidad con CloudWatch nativo.

| | |
|---|---|
| **Escenario** | A: acortador de URLs |
| **Aplicación** | [Shlink](https://github.com/shlinkio/shlink) (licencia MIT): se opera desde su imagen oficial, sin fork ni cambios de código |
| **Imagen pinneada** | `shlinkio/shlink:5.1.9@sha256:248d38c8d7fdba90d9e0c3c7ea9e73ef73ec9f54f7f46faf8f369153cc889aab` |
| **Base de datos** | RDS PostgreSQL 16 (`db.t3.micro`, single-AZ); en local `postgres:16.16` pinneado por digest |
| **Cómputo** | ECS Fargate (opción A de la sección 5.2) |
| **Observabilidad** | Camino 2: CloudWatch nativo (métricas, alarmas, dashboard RED/USE y Logs Insights) |
| **Región / entorno** | `us-east-2`, un único entorno `prod` |
| **Terraform / AWS provider** | `>= 1.10` (CI usa `1.17.1`) / `hashicorp/aws ~> 6.0` |

> Documentación complementaria: [arquitectura](docs/arquitectura.md) · [runbook](docs/runbook.md) · [observabilidad](observability/README.md) · [reporte técnico](REPORTE.md)

---

## Diagrama de arquitectura

```mermaid
flowchart TB
    user([Cliente HTTP]) -->|HTTP :80<br/>solo ALLOWED_CIDR| alb

    subgraph vpc["VPC 10.0.0.0/16 · us-east-2"]
        subgraph pub["Subnets públicas (2 AZ)"]
            alb[Application Load Balancer<br/>health check /rest/health]
        end
        subgraph priv["Subnets privadas (sin NAT)"]
            ecs[ECS Fargate<br/>Shlink 5.1.9 · 1 task]
            rds[(RDS PostgreSQL 16<br/>single-AZ)]
            vpce[VPC endpoints<br/>ecr.api · ecr.dkr · logs · secretsmanager · S3 gateway]
        end
        alb -->|:8080| ecs
        ecs -->|:5432| rds
        ecs -->|:443| vpce
    end

    vpce -.-> ecr[(ECR<br/>shlink-shlink)]
    vpce -.-> sm[Secrets Manager<br/>DB password · API key]
    vpce -.-> cw[CloudWatch<br/>logs · métricas · alarmas · dashboard]
    cw --> sns[SNS shlink-alerts]

    gha[GitHub Actions] -->|OIDC| iam[Roles IAM plan / deploy]
    iam --> tf[(S3 tfstate<br/>use_lockfile)]
    gha -->|pull · Trivy · push| ecr
```

Detalle de cada bloque y de las decisiones: [docs/arquitectura.md](docs/arquitectura.md).

---

## Estructura del repositorio

```
.
├── compose/                 # docker-compose.yml local + .env.example
├── infra/
│   ├── bootstrap/           # bucket de state + OIDC + roles de GitHub (apply manual, una vez)
│   ├── modules/
│   │   ├── network/         # VPC, subnets, security groups, VPC endpoints
│   │   └── compute/         # ECR, ECS Fargate, ALB, IAM de tasks, logs, API key
│   ├── main.tf              # composición de módulos
│   ├── database.tf          # RDS PostgreSQL + secreto de la contraseña
│   ├── observability.tf     # SNS, alarmas de SLO, dashboard, consultas de Logs Insights
│   ├── moved.tf             # migración de direcciones del state (refactor de módulos)
│   └── backend.tf           # state remoto en S3 con use_lockfile
├── observability/           # documentación de SLOs/alarmas y scripts de tráfico
├── .github/workflows/
│   ├── ci-cd.yaml           # validate → plan (PR) → deploy (push a main)
│   └── destruir.yaml        # destroy manual con confirmación tipeada
├── docs/
│   ├── arquitectura.md
│   └── runbook.md
├── REPORTE.md
└── README.md
```

---

## Entorno local (`docker compose up`)

Requisitos: Docker Desktop o Docker Engine con Compose v2.

```bash
cd compose
cp .env.example .env          # editar: usuario/contraseña de Postgres e INITIAL_API_KEY
docker compose up -d
docker compose ps             # esperar a que database quede "healthy"
```

Verificación:

```bash
curl -s http://localhost:8080/rest/health
# {"status":"pass",...}

# Crear una URL corta con la API key definida en .env
curl -s -X POST http://localhost:8080/rest/v3/short-urls \
  -H "X-Api-Key: <INITIAL_API_KEY>" -H "Content-Type: application/json" \
  -d '{"longUrl":"https://github.com/shlinkio/shlink"}'
```

Apagar y limpiar: `docker compose down -v` (`-v` borra también el volumen de Postgres).

> `.env` está en `.gitignore`; solo se versiona `.env.example` con valores de relleno.

---

## Despliegue desde cero

### Requisitos previos

- Cuenta de AWS y credenciales de **administrador local** (solo para el bootstrap).
- Terraform `>= 1.10`, AWS CLI v2 y `gh` (GitHub CLI) autenticado.

### Paso 1: bootstrap (manual, una sola vez)

Crea el bucket S3 del state, el proveedor OIDC de GitHub y los roles `shlink-github-plan-role` (solo lectura, para PRs) y `shlink-github-deploy-role` (environment `production`). El pipeline **no puede** aplicarlo por sí mismo: necesita justamente esos roles para autenticarse.

```bash
cd infra/bootstrap
terraform init
terraform plan      # revisar: el trust OIDC debe apuntar a este repositorio
terraform apply
terraform output
```

> Si se cambia de repositorio, hay que actualizar `github_repository` y los `sub` de `infra/bootstrap/oidc.tf`, y **volver a aplicar** el bootstrap. Si no, AWS rechaza el token OIDC aunque las variables de GitHub estén bien.

### Paso 2: configurar GitHub

| Tipo | Nombre | Valor |
|---|---|---|
| Variable | `AWS_PLAN_ROLE_ARN` | output `github_plan_role_arn` |
| Variable | `AWS_DEPLOY_ROLE_ARN` | output `github_deploy_role_arn` |
| Variable | `ALLOWED_CIDR` | tu IP pública en `/32` (obligatoria; el pipeline no abre el ALB a `0.0.0.0/0`) |
| Environment | `production` | *Required reviewers* = tu usuario · *Deployment branches* = `main` |

| Secret (opcional) | `ALERT_EMAIL` | email suscrito al SNS de alertas. Es *secret* y no *variable* porque el repo es público y el plan se publica en el resumen del job |

Para AWS no hace falta ningún secret: la autenticación es por OIDC. Al aplicar con `ALERT_EMAIL`, AWS envía un correo de confirmación que hay que aceptar.

```bash
R=<owner>/<repo>
gh variable set AWS_PLAN_ROLE_ARN   -R $R --body "<arn plan>"
gh variable set AWS_DEPLOY_ROLE_ARN -R $R --body "<arn deploy>"
gh variable set ALLOWED_CIDR        -R $R --body "$(curl -s https://checkip.amazonaws.com)/32"
```

### Paso 3: desplegar por el pipeline

1. Abrir un PR contra `main`: corren `validate` (fmt, validate, tflint, Checkov) y `plan` (solo lectura).
2. Hacer merge a `main`: corre `deploy`, que queda **esperando aprobación** del environment `production`.
3. Al aprobarlo, el pipeline:
   1. aplica solo el ECR (`-target`), porque la imagen tiene que existir antes que la task definition;
   2. hace pull de `shlinkio/shlink:<tag>@<digest>`, la escanea con **Trivy** (HIGH/CRITICAL bloquean salvo `.trivyignore`) y la sube a ECR;
   3. corre `terraform plan` y `apply` completos;
   4. verifica por API de AWS que el servicio ECS esté estable y los targets del ALB en `healthy`.

El tag de la imagen sale de una **única fuente de verdad**: la línea `shlinkio/shlink:` de `compose/docker-compose.yml`.

### Paso 3 (alternativo): despliegue manual local

```bash
cd infra
export TF_VAR_allowed_cidr="$(curl -s https://checkip.amazonaws.com)/32"
terraform init
terraform apply -target=module.compute.aws_ecr_repository.shlink -target=module.compute.aws_ecr_lifecycle_policy.shlink
ECR=$(aws ecr describe-repositories --repository-names shlink-shlink --query 'repositories[0].repositoryUri' --output text)
aws ecr get-login-password --region us-east-2 | docker login --username AWS --password-stdin "${ECR%/*}"
docker pull --platform linux/amd64 shlinkio/shlink:5.1.9
docker tag shlinkio/shlink:5.1.9 "$ECR:5.1.9" && docker push "$ECR:5.1.9"
terraform apply
```

### Variables de Terraform (`infra/`)

| Variable | Requerida | Default | Uso |
|---|---|---|---|
| `allowed_cidr` | sí | (ninguno) | CIDR con acceso HTTP al ALB |
| `container_image` | no | `5.1.9` | tag de la imagen en ECR |
| `alert_email` | no | `""` | suscripción email al SNS de alertas (no commitear; usar `TF_VAR_alert_email`) |
| `slo_availability_target` | no | `99.5` | SLO de disponibilidad (%) |
| `slo_latency_p95_seconds` | no | `0.5` | SLO de latencia p95 (s) |
| `slo_window_days` | no | `30` | ventana del SLO (informativa) |

### Probar el servicio desplegado

```bash
ALB=$(terraform -chdir=infra output -raw alb_dns_name)
curl -s "http://$ALB/rest/health"
API_KEY=$(aws secretsmanager get-secret-value --secret-id shlink-initial-api-key --query SecretString --output text)
curl -s -X POST "http://$ALB/rest/v3/short-urls" -H "X-Api-Key: $API_KEY" \
  -H "Content-Type: application/json" -d '{"longUrl":"https://github.com/shlinkio/shlink"}'
```

### Destruir (evitar costos)

**Actions → destruir → Run workflow**, escribiendo `DESTRUIR`. Requiere la misma aprobación del environment `production` y comparte el grupo de `concurrency` con el deploy, así que nunca corren los dos a la vez. **No** toca el bootstrap (bucket de state y roles OIDC).

---

## Seguridad

- Sin secretos en el repositorio: la contraseña de RDS y la API key inicial se generan con `random_password`, se guardan en **Secrets Manager** y ECS las inyecta en runtime vía `secrets`.
- GitHub → AWS por **OIDC**, con roles separados: el de `plan` es de solo lectura y está limitado a `pull_request`; el de `deploy` está limitado al environment `production`.
- Security groups encadenados: Internet → ALB (solo `ALLOWED_CIDR`:80) → app (:8080 solo desde el ALB) → RDS (:5432 solo desde la app).
- Las tasks corren en subnets privadas **sin NAT**: salen a ECR, Logs y Secrets Manager por VPC endpoints.
- Trivy sobre la imagen replicada y Checkov sobre Terraform; las excepciones están documentadas en `.trivyignore` y `.checkov.yaml`.
- Tags obligatorios en todos los recursos vía `default_tags`: `Project`, `Environment`, `Owner`, `ManagedBy=Terraform`.

---

## Evidencias del funcionamiento

> Capturas con marca de tiempo legible y contexto suficiente (URL, nombre del workflow, ID de task, nombre del dashboard). Guardarlas en `docs/evidencias/`.

1. **Pipeline**: ejecuciones recientes en la pestaña Actions, con un PR validado, el merge a `main` y el deploy posterior.
   `![Pipeline](docs/evidencias/01-actions.png)`
2. **Aplicación**: respuesta de `/rest/health` y creación y redirección de una URL corta a través del DNS del ALB.
   `![App](docs/evidencias/02-app.png)`
3. **Dashboard** `shlink-red-use` con los SLOs y su estado saludable.
   `![Dashboard](docs/evidencias/03-dashboard.png)`
4. **Alerta disparada** de forma intencional, con una breve descripción de cómo se generó la violación del SLO (ver [observability/README.md](observability/README.md)).
   `![Alerta](docs/evidencias/04-alerta.png)`
