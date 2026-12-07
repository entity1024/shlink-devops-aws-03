# Runbook: rollback de un deploy fallido de Shlink

| | |
|---|---|
| **Servicio** | Shlink en ECS Fargate (`shlink-cluster` / `shlink-service`), región `us-east-2` |
| **Cuándo usarlo** | Después de un deploy (cambio de tag de imagen o de infraestructura) el servicio no responde bien: el job `deploy` falla en la verificación, salta la alarma `shlink-unhealthy-hosts` o `shlink-slo-availability-5xx-rate`, o `/rest/health` deja de devolver `200` |
| **Objetivo** | Volver a la última versión que funcionaba y dejar `main` y el state de Terraform consistentes con lo que corre |
| **Tiempo estimado** | 5–10 min (vía A) · 15–25 min (vía B, incluye aprobación del pipeline) |

## Requisitos

- AWS CLI v2 con credenciales que puedan leer y actualizar ECS en la cuenta (`aws sts get-caller-identity` debe responder).
- Acceso de escritura al repositorio y permiso para aprobar el environment `production`.
- Tu IP dentro de `ALLOWED_CIDR` para poder probar el ALB por HTTP. Si cambió, actualizá la variable del repositorio.

Variables usadas en los comandos:

```bash
export AWS_REGION=us-east-2
CLUSTER=shlink-cluster
SERVICE=shlink-service
ALB=$(aws elbv2 describe-load-balancers --names shlink-alb --query 'LoadBalancers[0].DNSName' --output text)
TG=$(aws elbv2 describe-target-groups --names shlink-tg --query 'TargetGroups[0].TargetGroupArn' --output text)
```

---

## 1. Diagnóstico (2 min)

**1.1 ¿Qué revisión corre y cómo está el despliegue?**

```bash
aws ecs describe-services --cluster $CLUSTER --services $SERVICE \
  --query 'services[0].deployments[].{estado:rolloutState,taskdef:taskDefinition,deseadas:desiredCount,corriendo:runningCount,fallidas:failedTasks}' \
  --output table
```

| Lo que ves | Significa | Siguiente paso |
|---|---|---|
| Un solo deployment `COMPLETED` con la revisión **anterior** | El *circuit breaker* ya hizo rollback automático | Ir a **3. Vía B** para alinear `main` y el state |
| Un deployment `IN_PROGRESS` con `fallidas > 0` que crece | Las tasks nuevas no pasan el health check | Seguir con 1.2 |
| `COMPLETED` con la revisión **nueva**, pero la alarma de 5xx o latencia está en `ALARM` | La versión arranca, pero se comporta mal | Seguir con 1.2 y después **2. Vía A** |

**1.2 Causa visible.** Eventos del servicio, motivo de parada de las tasks y salud de los targets:

```bash
aws ecs describe-services --cluster $CLUSTER --services $SERVICE \
  --query 'services[0].events[:8].[createdAt,message]' --output text

for t in $(aws ecs list-tasks --cluster $CLUSTER --service-name $SERVICE --desired-status STOPPED --query 'taskArns[:3]' --output text); do
  aws ecs describe-tasks --cluster $CLUSTER --tasks $t \
    --query 'tasks[0].{motivo:stoppedReason,salida:containers[0].exitCode,razon:containers[0].reason}' --output table
done

aws elbv2 describe-target-health --target-group-arn $TG \
  --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State,TargetHealth.Reason]' --output table
```

**1.3 Logs del contenedor** (últimos 15 min):

```bash
aws logs tail /ecs/shlink-shlink --since 15m --format short | tail -50
```

Errores típicos y lo que suelen indicar:

| Mensaje | Causa probable |
|---|---|
| `CannotPullContainerError` / `image not found` | El tag no existe en ECR (se cambió `compose/docker-compose.yml` sin que el pipeline replicara la imagen) |
| `ResourceInitializationError ... secretsmanager` | Falla el endpoint de Secrets Manager o falta el permiso del execution role |
| `SQLSTATE` / `Connection refused` a `:5432` | RDS no disponible o cambió el SG `shlink-db-sg` |
| `Target.FailedHealthChecks` sin errores en logs | La app tarda más que el `health_check_grace_period` (240 s) en migrar y arrancar |

Anotá **la revisión que funcionaba** (`shlink-shlink:<N>`) y **la que falla** (`shlink-shlink:<M>`):

```bash
aws ecs list-task-definitions --family-prefix shlink-shlink --sort DESC --max-items 5 --output table
```

---

## 2. Vía A: rollback inmediato desde la consola o CLI (mitigación)

Usala cuando hay impacto **ahora** y no podés esperar la aprobación del pipeline. Restaura el servicio en minutos, pero deja *drift* con Terraform, así que **siempre** hay que terminar con la vía B.

```bash
GOOD=shlink-shlink:<N>      # revisión que funcionaba

aws ecs update-service --cluster $CLUSTER --service $SERVICE --task-definition $GOOD
aws ecs wait services-stable --cluster $CLUSTER --services $SERVICE
```

Verificá con el paso **4**. Si quedó bien, avisá en el canal del equipo: *"Rollback manual de shlink-service a $GOOD. Falta alinear main (vía B)."*

> La revisión anterior apunta a un tag que **sigue existiendo** en ECR: el repo es `IMMUTABLE` y el lifecycle conserva las últimas 10 imágenes. Si la revisión buena referencia una imagen ya expirada, la vía A no sirve: pasá directo a la vía B.

---

## 3. Vía B: rollback por el pipeline (fuente de verdad)

El tag desplegado sale de la línea `shlinkio/shlink:` de `compose/docker-compose.yml`. Para revertir, se revierte el commit en `main` **por PR**, igual que cualquier cambio.

```bash
git switch main && git pull
git log --oneline -5 -- compose/docker-compose.yml infra/    # identificar el commit que rompió
git switch -c revertir/deploy-fallido
git revert <sha_del_commit_malo>
git push -u origin revertir/deploy-fallido
gh pr create --base main --title "revert: rollback del deploy fallido" \
  --body "Rollback de <sha>. Síntoma: <...>. Ver runbook docs/runbook.md"
```

1. Esperá que `validate` y `plan` pasen en el PR. El `plan` debe mostrar el cambio de imagen o task definition de vuelta a la versión anterior.
   - Si ejecutaste la vía A, el plan puede mostrar **sin cambios** en la task definition (ya coincide) o un cambio de revisión. En los dos casos es lo esperado.
2. Merge a `main` y aprobación del environment `production`.
3. El job `deploy` detecta que el tag ya existe en ECR, así que omite el pull, Trivy y el push. Después aplica y verifica que ECS esté estable y los targets en `healthy`.

---

## 4. Verificación

```bash
# Health por HTTP (desde una IP permitida en ALLOWED_CIDR)
curl -s -o /dev/null -w "%{http_code}\n" "http://$ALB/rest/health"      # esperado: 200

# Targets
aws elbv2 describe-target-health --target-group-arn $TG \
  --query 'TargetHealthDescriptions[].TargetHealth.State' --output text  # esperado: healthy

# Una redirección real (crear una URL corta y seguirla)
API_KEY=$(aws secretsmanager get-secret-value --secret-id shlink-initial-api-key --query SecretString --output text)
SHORT=$(curl -s -X POST "http://$ALB/rest/v3/short-urls" -H "X-Api-Key: $API_KEY" \
  -H "Content-Type: application/json" -d '{"longUrl":"https://example.com"}' | sed -E 's/.*"shortUrl":"([^"]+)".*/\1/')
curl -s -o /dev/null -w "%{http_code} -> %{redirect_url}\n" "$SHORT"      # esperado: 302 -> https://example.com

# Alarmas de vuelta en OK (puede tardar 1-2 periodos de 5 min)
aws cloudwatch describe-alarms --alarm-name-prefix shlink- \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
```

Criterio de cierre: `200` en health, todos los targets en `healthy`, la redirección responde `302` y las tres alarmas están en `OK`.

---

## 5. Caso especial: la versión nueva migró el schema

Shlink ejecuta sus migraciones de base de datos **al arrancar**, y esas migraciones solo van hacia adelante. Si la versión que falló llegó a migrar el schema, la versión anterior puede no arrancar contra la base migrada. Lo vas a notar porque, después del rollback, siguen los errores `SQLSTATE` o de columnas inexistentes en los logs.

En ese caso hay que restaurar RDS al momento anterior al deploy. El backup retiene **1 día** (`backup_retention_period = 1`), así que la restauración point-in-time solo funciona dentro de esa ventana:

```bash
T="2026-01-01T12:00:00Z"   # hora UTC ANTERIOR al inicio del deploy fallido (ver la hora del job en Actions)

aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier shlink-postgres \
  --target-db-instance-identifier shlink-postgres-restaurada \
  --restore-time "$T" \
  --db-subnet-group-name shlink-db-subnets \
  --vpc-security-group-ids $(aws ec2 describe-security-groups --filters Name=group-name,Values=shlink-db-sg --query 'SecurityGroups[0].GroupId' --output text) \
  --no-publicly-accessible
aws rds wait db-instance-available --db-instance-identifier shlink-postgres-restaurada
```

Pasar el tráfico a la instancia restaurada implica cambiar `DB_HOST` en la task definition, y eso es un cambio de Terraform: importar o renombrar la instancia en el state. **Escalá antes de hacerlo.** Es una operación con pérdida de los datos escritos desde `$T` y hay que decidirla con el responsable del servicio.

---

## 6. Después del incidente

- [ ] `main`, el state de Terraform y el servicio corren la misma versión: `terraform plan` en un PR no muestra cambios.
- [ ] Registrar en el reporte o postmortem: síntoma, cómo se detectó (qué alarma), causa raíz, vía de rollback usada y tiempo hasta la recuperación.
- [ ] Si la causa fue una imagen nueva, no volver a subir ese tag: el repo es `IMMUTABLE`, así que el siguiente intento usa un tag distinto.
- [ ] Revisar si el consumo del error budget (dashboard `shlink-red-use`, panel *SLI disponibilidad*) obliga a congelar cambios.
