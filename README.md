# Shlink en AWS: proyecto final DevOps & Cloud Computing

Operación en producción del acortador de URLs **Shlink** sobre AWS (ECS Fargate + ALB + RDS PostgreSQL), con Terraform, CI/CD en GitHub Actions con OIDC (sin access keys) y observabilidad con CloudWatch nativo.

| | |
|---|---|
| **Escenario** | A: acortador de URLs |
| **Aplicación** | [Shlink](https://github.com/shlinkio/shlink) 5.1.9 (MIT), imagen oficial pinneada por digest, sin cambios de código |
| **Infraestructura** | ECS Fargate · ALB · RDS PostgreSQL 16 (`db.t3.micro`) · `us-east-2` · entorno único `prod` |
| **Observabilidad** | CloudWatch: métricas, alarmas de SLO, dashboard RED/USE, Logs Insights y alertas por email (SNS) |
| **Herramientas** | Terraform `>= 1.10` · `hashicorp/aws ~> 6.0` · Trivy · Checkov · tflint |

Más detalle: [arquitectura y diagrama](docs/arquitectura.md) · [runbook](docs/runbook.md) · [observabilidad](observability/README.md) · [reporte técnico](REPORTE.md)

## Estructura

| Ruta | Contenido |
|---|---|
| `compose/` | entorno local con Docker Compose |
| `infra/` | Terraform: módulos `network` y `compute`, RDS, observabilidad, state en S3 |
| `infra/bootstrap/` | bucket del state y roles OIDC de GitHub (se aplica a mano, una vez) |
| `.github/workflows/` | `ci-cd.yaml` (validate → plan → deploy) y `destruir.yaml` |
| `observability/` | SLOs, alarmas y scripts para generar tráfico |

## Entorno local

```bash
cd compose
cp .env.example .env    # completar credenciales de Postgres e INITIAL_API_KEY
docker compose up -d
curl -s http://localhost:8080/rest/health
```

Apagar con `docker compose down -v`.

## Despliegue en AWS

1. **Bootstrap** (credenciales de administrador local): `cd infra/bootstrap && terraform init && terraform apply`. Crea el bucket del state y los roles `shlink-github-plan-role` y `shlink-github-deploy-role`.
2. **GitHub**: variables `AWS_PLAN_ROLE_ARN`, `AWS_DEPLOY_ROLE_ARN` y `ALLOWED_CIDR` (tu IP en `/32`). Secret opcional `ALERT_EMAIL`. Environment `production` con aprobación obligatoria y limitado a `main`.
3. **Pipeline**: un PR corre `validate` (fmt, tflint, Checkov) y `plan`. El merge a `main` corre `deploy`, que espera aprobación y luego replica la imagen a ECR tras escanearla con Trivy, aplica Terraform y verifica que ECS y el ALB estén sanos.
4. **Destruir**: *Actions → destruir → Run workflow*, escribiendo `DESTRUIR`. No toca el bootstrap.

Probar el servicio desplegado:

```bash
ALB=$(terraform -chdir=infra output -raw alb_dns_name)
curl -s "http://$ALB/rest/health"
```

## Seguridad

- Sin secretos en el repo: la contraseña de RDS y la API key viven en **Secrets Manager** y ECS las inyecta en runtime.
- GitHub → AWS por **OIDC**, con un rol de solo lectura para PRs y otro de deploy limitado al environment `production`.
- Security groups encadenados (Internet → ALB → app → RDS) y tasks en subnets privadas sin NAT, con VPC endpoints.

## Evidencias

Capturas en [`docs/evidencias/`](docs/evidencias/), con fecha y hora visibles.

| # | Qué muestra | Captura |
|---|---|---|
| 1 | Pipeline en GitHub Actions: PR validado, merge a `main` y deploy | ![Pipeline en GitHub Actions](docs/evidencias/Github-Actions.gif) |
| 2 | Aplicación probada desde Postman: `/rest/health`, creación y redirección de una URL corta por el ALB | ![Funcionamiento en Postman](docs/evidencias/Funcionamiento-Postman.gif) |
| 3 | CloudWatch: dashboard `shlink-red-use` y resumen de alarmas, con el SLO de latencia p95 en `ALARM` | ![Panel de CloudWatch](docs/evidencias/Panel-Cloudwatch.gif) |
| 4 | Alarma `shlink-slo-availability-5xx-rate` forzada a `ALARM` con `aws cloudwatch set-alarm-state` (sin afectar la app) y emails de SNS recibidos: ALARM y vuelta a OK ([otras formas de dispararla](observability/README.md)) | ![Notificación por correo](docs/evidencias/Notificacion-Correo.gif) |
