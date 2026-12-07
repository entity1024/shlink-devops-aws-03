# Arquitectura

Descripción técnica de la solución desplegada. Las justificaciones personales de cada decisión van en el [REPORTE.md](../REPORTE.md). Este documento describe **qué** hay y **cómo** se conecta.

## Diagrama

```mermaid
flowchart TB
    user([Cliente HTTP]) -->|HTTP :80| alb

    subgraph vpc["VPC 10.0.0.0/16 · us-east-2"]
        subgraph pub["Subnets públicas 10.0.1.0/24 · 10.0.2.0/24"]
            alb[ALB shlink-alb<br/>listener :80 → TG shlink-tg]
        end
        subgraph priv["Subnets privadas 10.0.11.0/24 · 10.0.12.0/24 (sin NAT)"]
            ecs[ECS Fargate · shlink-service<br/>1 task · 0.25 vCPU · 1 GB]
            rds[(RDS shlink-postgres<br/>PostgreSQL 16 · db.t3.micro)]
            vpce[Interface endpoints<br/>ecr.api · ecr.dkr · logs · secretsmanager]
        end
        s3gw[S3 gateway endpoint]
        alb -->|:8080| ecs
        ecs -->|:5432| rds
        ecs -->|:443| vpce
        ecs -->|:443| s3gw
    end

    vpce -.-> ecr[(ECR shlink-shlink<br/>IMMUTABLE · scan on push)]
    vpce -.-> sm[Secrets Manager<br/>shlink-database-password<br/>shlink-initial-api-key]
    vpce -.-> logs[CloudWatch Logs<br/>/ecs/shlink-shlink]
    alb -.métricas.-> cw[CloudWatch<br/>alarmas + dashboard shlink-red-use]
    cw --> sns[SNS shlink-alerts]
```

## Bloques

### Red: `infra/modules/network`

| Recurso | Detalle |
|---|---|
| VPC | `10.0.0.0/16`, DNS support y hostnames habilitados |
| Subnets públicas | 2 (us-east-2a/b), ruta `0.0.0.0/0` al Internet Gateway; alojan el ALB |
| Subnets privadas | 2 (us-east-2a/b), **sin ruta a Internet**; alojan ECS y RDS |
| VPC endpoints | Interface: `ecr.api`, `ecr.dkr`, `logs`, `secretsmanager`. Gateway: `s3` (capas de imágenes de ECR) |

Hay dos AZ porque el ALB y el DB subnet group de RDS **exigen** subnets en al menos dos zonas. La carga en sí corre single-AZ (1 task, RDS sin multi-AZ), que es lo que fija el alcance del proyecto.

Las tasks no tienen NAT Gateway. Todo el tráfico saliente necesario (pull de la imagen, envío de logs, lectura de secretos) va por los VPC endpoints.

#### Security groups

Las reglas se declaran como recursos separados (`aws_vpc_security_group_*_rule`) para evitar dependencias circulares entre SGs.

| SG | Ingress | Egress |
|---|---|---|
| `shlink-alb-sg` | TCP 80 desde `allowed_cidr` | TCP 8080 → `shlink-app-sg` |
| `shlink-app-sg` | TCP 8080 desde `shlink-alb-sg` | 443 → `shlink-vpce-sg`, 443 → prefix list de S3, 5432 → `shlink-db-sg` |
| `shlink-db-sg` | TCP 5432 desde `shlink-app-sg` | (ninguno) |
| `shlink-vpce-sg` | TCP 443 desde `shlink-app-sg` | (ninguno) |

### Cómputo: `infra/modules/compute`

| Recurso | Detalle |
|---|---|
| ECR `shlink-shlink` | `IMMUTABLE`, `scan_on_push`, lifecycle que conserva las 10 imágenes más recientes, `force_delete` para que el destroy quede limpio |
| ECS cluster / service | `shlink-cluster` / `shlink-service`, Fargate, `desired_count = 1`, sin IP pública |
| Task definition | 256 CPU / 1024 MB, `X86_64`, puerto 8080, logs `awslogs` |
| Deployment circuit breaker | `enable = true`, `rollback = true`: si la nueva revisión no se estabiliza, ECS vuelve sola a la anterior |
| ALB / target group | `shlink-alb` / `shlink-tg`, `target_type = ip`, `deregistration_delay = 30` s |
| Health check | `GET /rest/health`, matcher `200`, intervalo 30 s, healthy 2, unhealthy 3. El servicio tiene un `health_check_grace_period` de 240 s (las migraciones de Shlink corren al arrancar) |

#### Configuración de la aplicación

| Variable | Origen |
|---|---|
| `DEFAULT_DOMAIN` | DNS del ALB (`environment`) |
| `IS_HTTPS_ENABLED` | `false` (`environment`; no hay ACM por alcance) |
| `DB_DRIVER`, `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER` | `environment` |
| `DB_PASSWORD` | Secrets Manager `shlink-database-password` (`secrets`) |
| `INITIAL_API_KEY` | Secrets Manager `shlink-initial-api-key` (`secrets`) |

#### IAM de las tasks

- **Execution role** (`shlink-ecs-execution-role`): `AmazonECSTaskExecutionRolePolicy`, más `secretsmanager:GetSecretValue` **solo** sobre los dos ARNs de los secretos.
- **Task role** (`shlink-ecs-task-role`): sin permisos, porque Shlink no llama a ninguna API de AWS.

### Datos: `infra/database.tf`

| Parámetro | Valor |
|---|---|
| Motor | PostgreSQL `16` (AWS elige la menor disponible; en local `16.16`) |
| Instancia | `db.t3.micro`, 20 GB `gp3`, cifrado en reposo |
| Red | subnets privadas, `publicly_accessible = false`, solo desde `shlink-app-sg` |
| Alta disponibilidad | `multi_az = false` (fuera de alcance) |
| Backups | `backup_retention_period = 1` (habilita restauración point-in-time de 1 día) |
| Destroy | `skip_final_snapshot = true`, `deletion_protection = false` (entorno de laboratorio) |

El schema lo crea y migra **Shlink al arrancar**: la imagen oficial ejecuta las migraciones de Doctrine en el entrypoint. No hay un paso de migración separado en el pipeline.

### Observabilidad: `infra/observability.tf`

Shlink 5.1.9 no expone métricas Prometheus, así que los SLIs se miden desde el ALB (namespace `AWS/ApplicationELB`). El detalle completo está en [observability/README.md](../observability/README.md).

| Componente | Contenido |
|---|---|
| Dashboard `shlink-red-use` | Fila **RED** (RequestCount, 4xx/5xx, tasa de 5xx frente al error budget, latencia p50/p95/p99, hosts healthy/unhealthy), fila **USE** (CPU/memoria de ECS, CPU/conexiones de RDS) y logs recientes |
| Alarma `shlink-slo-availability-5xx-rate` | tasa de 5xx del target > 0.5 % (SLO 99.5 %), 2 de 2 periodos de 5 min, solo con ≥ 10 peticiones |
| Alarma `shlink-slo-latency-p95` | p95 de `TargetResponseTime` > 0.5 s, 2 de 2 periodos de 5 min |
| Alarma `shlink-unhealthy-hosts` | `UnHealthyHostCount` ≥ 1, 2 de 3 minutos |
| SNS `shlink-alerts` | recibe ALARM y OK; suscripción email opcional (`alert_email`) |
| Métricas custom `Shlink/App` | 5 *metric filters* sobre el access log de Shlink: redirects exitosos, códigos inválidos, 5xx de la app, errores internos y short URLs creadas. Shlink 5.1.9 no expone `/metrics` (verificado: 404) |
| Logs Insights | 5 consultas guardadas `shlink/*` (por request_id, errores, parseo por nivel, volumen por minuto, línea de tiempo) |

### State y bootstrap: `infra/bootstrap`

| Recurso | Detalle |
|---|---|
| Bucket `shlink-devops-tfstate-<account_id>` | state de `bootstrap/` y `prod/`, cifrado, locking nativo con `use_lockfile` (sin DynamoDB) |
| Proveedor OIDC | `token.actions.githubusercontent.com`, audiencia `sts.amazonaws.com` |
| `shlink-github-plan-role` | trust: `sub = repo:<repo>:pull_request`. Permisos: `ReadOnlyAccess`, más lectura del state y escritura **solo** del `.tflock` |
| `shlink-github-deploy-role` | trust: `sub = repo:<repo>:environment:production`. Permisos: 3 políticas acotadas por servicio, región y prefijo `shlink-*` (state, cómputo, datos). `iam:PassRole` limitado a `ecs-tasks.amazonaws.com`; `AttachRolePolicy` limitado a la política de execution de ECS, para evitar escalada |

El bootstrap se aplica **a mano**: el pipeline necesita esos roles para autenticarse, así que no puede crearlos él mismo.

## Pipeline CI/CD

```mermaid
flowchart LR
    pr[pull_request → main] --> v1[validate<br/>fmt · validate · tflint · Checkov]
    v1 --> plan[plan<br/>rol OIDC solo lectura]

    push[push → main] --> v2[validate]
    v2 --> gate{{environment production<br/>aprobación manual}}
    gate --> ecrapply[apply -target ECR]
    ecrapply --> pull[pull imagen pinneada<br/>tag + digest]
    pull --> trivy[Trivy HIGH/CRITICAL]
    trivy --> pushimg[push a ECR]
    pushimg --> apply[plan + apply completo]
    apply --> verify[verificación API<br/>ECS stable + targets healthy]

    manual[workflow_dispatch<br/>DESTRUIR] --> gate2{{environment production}}
    gate2 --> destroy[terraform destroy<br/>+ chequeo de huérfanos]
```

- **Concurrency**: `deploy` y `destruir` comparten el grupo `terraform-prod-state` con `cancel-in-progress: false`, así que nunca hay dos operaciones sobre el state a la vez ni se cancela un apply a medias. `plan` usa un grupo por número de PR.
- **Sin `continue-on-error`** en pasos críticos. El único aviso no bloqueante es el chequeo de huérfanos de `destruir.yaml`, porque la API de tags es de consistencia eventual; está documentado en el propio workflow.
- **Acciones de terceros pinneadas por SHA**, con la versión en comentario.

## Versiones pinneadas

| Componente | Versión |
|---|---|
| Shlink | `5.1.9@sha256:248d38c8…889aab` |
| PostgreSQL (RDS) | `16` (major) |
| PostgreSQL (local) | `16.16@sha256:ce811508…65dc37a` |
| Terraform (CI) | `1.17.1` |
| AWS provider | `~> 6.0` (fijado en `.terraform.lock.hcl`) |
| tflint / Checkov | `v0.66.0` / `3.4.14` |
