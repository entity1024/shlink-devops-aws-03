# Observabilidad (Camino 2: CloudWatch nativo)

Implementado en `infra/observability.tf` (root), que consume los outputs de `module.compute` (ALB, target group, ECS, log group).
Recursos: dashboard `shlink-red-use`, 3 alarmas, topic SNS `shlink-alerts` (+ suscripcion email opcional) y 5 consultas guardadas de Logs Insights.

## Que se mide y de donde

Shlink 5.1.9 **no expone metricas Prometheus**: ni la documentacion de variables de entorno
(<https://getshlink.org/documentation/environment-variables/>, antes shlink.io) ni el CHANGELOG
(<https://github.com/shlinkio/shlink/blob/main/CHANGELOG.md>) mencionan `/metrics`, Prometheus u OpenTelemetry.
Lo unico relacionado es `LOGS_FORMAT` (`console`|`json`). Por tanto las fuentes de SLI son las metricas
del ALB y del target group (namespace `AWS/ApplicationELB`), medidas desde el exterior de la app.
**Verificado en produccion (2026-12-07)**: `GET /metrics`, `/rest/metrics`, `/rest/v3/metrics` y `/prometheus` devuelven 404 contra el
puerto de la app (8080, via ALB). Por eso, ademas del ALB, la senal propia de la aplicacion se obtiene de su **access log** con
*metric filters* (ver "Metricas custom de la aplicacion").

| Capa | Metricas |
|---|---|
| RED (ALB/target group) | `RequestCount`, `HTTPCode_Target_4XX/5XX_Count`, `HTTPCode_ELB_4XX/5XX_Count`, `TargetResponseTime` (p50/p95/p99), `HealthyHostCount`, `UnHealthyHostCount` |
| USE (ECS) | `AWS/ECS` `CPUUtilization`, `MemoryUtilization` (sin Container Insights) |
| USE (RDS) | `AWS/RDS` `CPUUtilization`, `DatabaseConnections` |
| Aplicacion (custom) | `Shlink/App`: `RedirectsExitosos`, `CodigosInvalidos`, `Respuestas5xxApp`, `ErroresShlink`, `ShortUrlsCreadas` (metric filters) |
| Logs | Log group `/ecs/shlink-shlink` (7 dias), consultas guardadas `shlink/...` |

## Metricas custom de la aplicacion (metric filters)

Shlink escribe una linea de access log por peticion. El servidor de la imagen la envuelve asi (verificado en produccion):

```
time=2026-12-07T15:50:44.010Z level=INFO msg="[2026-12-07T15:50:44.010170+00:00] [<request_id>] Access.INFO - GET /trafico-demo 302 0" logger=server
```

`infra/observability.tf` define un `aws_cloudwatch_log_metric_filter` por metrica (namespace `Shlink/App`, valor 1 por coincidencia, 0 por defecto).
Los patrones se validaron con `aws logs test-metric-filter` contra lineas reales:

| Metrica | Patron (resumen) | Que mide |
|---|---|---|
| `RedirectsExitosos` | `GET /<codigo> 30[12]` | redirects de short URLs validas (caso de uso principal) |
| `CodigosInvalidos` | `GET /<codigo> 404` | codigos inexistentes; excluye los 404 de `/rest/...` |
| `Respuestas5xxApp` | `<METODO> <ruta> 5xx` | 5xx generados por Shlink (vision de la app, complementa `HTTPCode_Target_5XX_Count`) |
| `ErroresShlink` | `Shlink.ERROR/CRITICAL/ALERT/EMERGENCY` | errores internos registrados (no WARNING) |
| `ShortUrlsCreadas` | `POST /rest/v<n>/short-urls 200` | altas por la API (actividad de negocio) |

El dashboard tiene una fila *Aplicacion* con estas series y la **tasa de codigos invalidos** (`100 * CodigosInvalidos / (RedirectsExitosos + CodigosInvalidos)`),
que es la metrica "tasa de errores 4xx (codigos invalidos)" que la guia propone para el escenario A.

Limitaciones: depende del formato del log (si una version futura de Shlink lo cambia, los filtros dejan de contar; revisar al subir de version);
las metricas aparecen con la latencia de ingestion de CloudWatch Logs (~1 min); no hay latencia por peticion en el access log, por eso el SLO
de latencia sigue saliendo del ALB.

## SLI, SLO y error budget

- **SLI**: indicador cuantitativo de la calidad percibida (una razon o un percentil medido).
- **SLO**: objetivo numerico sobre un SLI en una ventana de tiempo.
- **Error budget**: `100% - SLO`; cuanto se puede fallar en la ventana sin incumplir. Si se consume, se prioriza fiabilidad sobre features.

| # | SLO | SLI | Objetivo (variable) | Ventana |
|---|---|---|---|---|
| 1 | Disponibilidad | `100 * (1 - HTTPCode_Target_5XX_Count / RequestCount)` | `slo_availability_target` = 99.5% (budget 0.5%) | 30 d (`slo_window_days`) |
| 2 | Latencia | p95 de `TargetResponseTime` | `slo_latency_p95_seconds` = 0.5 s | 30 d |

Referencia del budget a 30 d: 99.5% equivale a ~3.6 h de indisponibilidad total equivalente (0.5% de 720 h).
Los valores son defaults; el estudiante debe justificar los suyos en su reporte (el trafico es muy bajo y la app es una
redireccion con consulta a BD, por eso 99.5% y 0.5 s). Se cambian con `-var` o en `infra/variables.tf`.
Las 4xx no cuentan contra el SLO (son errores del cliente, p. ej. short URL inexistente).

## Alarmas

| Alarma | Condicion | Notas |
|---|---|---|
| `shlink-slo-availability-5xx-rate` | tasa de 5xx > `100 - SLO` % en 2 de 2 periodos de 5 min | metric math; solo se evalua con >= 10 peticiones por periodo (`alarm_min_requests`); `treat_missing_data = notBreaching` |
| `shlink-slo-latency-p95` | p95 `TargetResponseTime` > 0.5 s en 2 de 2 periodos de 5 min | `notBreaching` si no hay trafico |
| `shlink-unhealthy-hosts` | `UnHealthyHostCount` >= 1 en 2 de 3 minutos | complementaria |

Todas notifican a `shlink-alerts` (ALARM y OK). Con `alert_email` vacio no hay suscripcion; con valor, AWS envia un email de
**confirmacion que hay que aceptar**. No commitees tu email: `$env:TF_VAR_alert_email="tu@correo"` o `-var`.

## Como disparar las alertas (seguro y reversible)

Variables: `ALB=$(terraform output -raw alb_dns_name)` (en `infra`).

1. **Camino de notificacion (sin trafico, lo mas rapido)**. No toca la app:
   ```
   aws cloudwatch set-alarm-state --region us-east-2 --alarm-name shlink-slo-availability-5xx-rate --state-value ALARM --state-reason "prueba manual"
   ```
   Llega el email; CloudWatch vuelve a OK en la siguiente evaluacion (o forzarlo con `--state-value OK`).
2. **Errores reales 4xx** (visibles en el dashboard, no disparan el SLO): rafaga a una URL inexistente con
   `observability/generate-traffic.sh` o `generate-traffic.ps1` (modo `notfound`).
3. **Disparar el SLO de disponibilidad de verdad (5xx)**: hace falta que la app devuelva 5xx. Opcion controlada: escalar a 0 el servicio
   (`aws ecs update-service --cluster shlink-cluster --service shlink-service --desired-count 0`) y lanzar la rafaga: el ALB responde
   503 (`HTTPCode_ELB_5XX_Count`), visible en el dashboard pero que **no** entra en la alarma de disponibilidad (esta mide `Target_5XX`);
   tampoco dispara `unhealthy-hosts` (sin targets registrados no hay `UnHealthyHostCount`). Para 5xx del target hay que provocar un fallo
   de la app (p. ej. parar RDS brevemente; comportamiento esperado, no verificado). Restaurar despues. Hazlo solo en una ventana
   acordada: cambia el estado de produccion. La via 1 es la recomendada para la entrega.
4. **Latencia**: bajar temporalmente el umbral para provocarla sin dañar nada:
   `terraform apply -var slo_latency_p95_seconds=0.001` (cualquier trafico lo supera), generar trafico 10 min, y revertir con `apply` sin la variable.

Evidencia a capturar (con fecha/hora visibles): (a) dashboard RED durante la prueba con la linea de umbral; (b) alarma en estado `In alarm`
en la consola y su historial (`aws cloudwatch describe-alarm-history`); (c) el email de SNS recibido y el de vuelta a OK; (d) consulta de
Logs Insights sobre la misma ventana; (e) salida de `terraform plan/apply` de este modulo.

## Logs: formato, busqueda y correlacion

Segun el codigo de Shlink (<https://github.com/shlinkio/shlink/blob/main/config/autoload/logger.global.php>) el formato de linea es
`[%datetime%] [<request id>] %channel%.%level_name% - %message%`: **si incluye un request id** (middleware `RequestIdMiddleware`; CHANGELOG 4.0.0/4.1.0).
No verificado: el nombre exacto de la cabecera de respuesta (probablemente `X-Request-Id`), que el logger de acceso lo incluya en cada peticion HTTP
con el contenedor oficial, ni la forma del modo `json`. Verificarlo en vivo con la consulta `parseado-request-id-nivel` antes de afirmarlo en el reporte.
Los logs salen por stderr y `awslogs` los envia a `/ecs/shlink-shlink`.

Consultas guardadas (CloudWatch > Logs Insights > Consultas guardadas, prefijo `shlink/`):
`buscar-por-request-id` (sustituir `REQUEST_ID_AQUI`), `errores-y-warnings`, `parseado-request-id-nivel`,
`volumen-por-minuto-y-nivel`, `linea-de-tiempo-ventana-incidente`.

Correlacion metrica-log: en el dashboard fijar el rango del pico (p. ej. 5xx), abrir Logs Insights con el **mismo rango UTC** y ejecutar
`volumen-por-minuto-y-nivel` o `linea-de-tiempo-ventana-incidente`.

Opcion NO implementada: access logs del ALB a S3 (trae `trace_id` = `X-Amzn-Trace-Id`, URL, codigo y tiempos por peticion, lo que permitiria
correlacion exacta por peticion). Requiere un bucket S3 con politica para el servicio ELB, ciclo de vida y Athena para consultar; anade coste y un recurso mas. Solo si hace falta correlacion peticion a peticion.

## Coste adicional aproximado (no verificado, us-east-2)

Dashboard: 3 primeros gratis/cuenta, luego ~3 USD/mes. Alarmas estandar ~0.10 USD/mes cada una; la de metric math cuenta como alarma de metrica por cada metrica
consultada (~0.30 USD/mes). Metricas de alta resolucion/percentiles en alarmas: ~0.30 USD/mes. SNS email: practicamente 0. Logs Insights: 0.005 USD/GB escaneado.
Total aprox. 1-4 USD/mes. Sin Container Insights (anadiria ~ coste por metricas/logs de rendimiento).

## Alternativa Prometheus (no implementada, no hay endpoint)

Si una version futura de Shlink expusiera `/metrics`, el diseno sin NAT seria un sidecar CloudWatch Agent (imagen en ECR, scrape Prometheus a `localhost:<puerto>`,
publicacion por el VPC endpoint de CloudWatch/Logs) con EMF. Habria que anadir endpoints de `monitoring`/`logs` si faltan y ~0.30 USD/metrica/mes.

## Ayuda de trafico

`observability/generate-traffic.sh` y `generate-traffic.ps1` (sin secretos): reciben la URL base del ALB y el modo (`ok` | `notfound`) y el numero de peticiones.
