locals {
  # Presupuesto de error (%) derivado del SLO de disponibilidad.
  error_budget_pct = 100 - var.slo_availability_target

  alb_dims = ["LoadBalancer", module.compute.alb_arn_suffix]
  tg_dims  = ["TargetGroup", module.compute.target_group_arn_suffix, "LoadBalancer", module.compute.alb_arn_suffix]
  ecs_dims = ["ClusterName", module.compute.ecs_cluster_name, "ServiceName", module.compute.ecs_service_name]
  rds_dims = ["DBInstanceIdentifier", aws_db_instance.main.identifier]

  dashboard_name = "${local.project_name}-red-use"
}

# ================================================================ SNS (alertas)
# Sin SSE con la clave aws/sns: CloudWatch Alarms no puede publicar en un topic
# cifrado con la clave gestionada por AWS (haria falta una CMK).
resource "aws_sns_topic" "alerts" {
  name = "${local.project_name}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  # count no admite valores sensitive; el booleano "hay email" no revela el email.
  count = nonsensitive(var.alert_email != "") ? 1 : 0

  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ================================================================ METRICAS DE APLICACION (desde logs)
# Shlink 5.1.9 no expone /metrics (verificado: 404 en /metrics, /rest/metrics,
# /rest/v3/metrics y /prometheus). La señal propia de la app es su access log:
#   ... Access.INFO - <METODO> <RUTA> <STATUS> <BYTES>
# Cada metric filter convierte esas lineas en una metrica custom del namespace
# Shlink/App. Patrones validados con `aws logs test-metric-filter` contra
# lineas reales del log group.
locals {
  app_metrics_namespace = "Shlink/App"

  app_metric_filters = {
    # Redirect de una short URL valida (302/301). [a-zA-Z0-9_-]+ excluye rutas
    # con "/" (la API REST), asi que solo cuenta /<shortCode>.
    RedirectsExitosos = "%Access\\.INFO - GET /[a-zA-Z0-9_-]+ 30[12] %"
    # Codigo corto inexistente (404 en /<shortCode>). Los 404 de /rest/... no cuentan.
    CodigosInvalidos = "%Access\\.INFO - GET /[a-zA-Z0-9_-]+ 404 %"
    # Respuestas 5xx generadas por la propia app (cualquier metodo y ruta).
    Respuestas5xxApp = "%Access\\.INFO - [A-Z]+ [^ ]+ 5[0-9][0-9] %"
    # Errores internos registrados por Shlink (no WARNING).
    ErroresShlink = "?\"Shlink.ERROR\" ?\"Shlink.CRITICAL\" ?\"Shlink.ALERT\" ?\"Shlink.EMERGENCY\""
    # Alta de short URLs por la API REST (actividad de negocio).
    ShortUrlsCreadas = "%Access\\.INFO - POST /rest/v[0-9]+/short-urls 200 %"
  }
}

resource "aws_cloudwatch_log_metric_filter" "app" {
  for_each = local.app_metric_filters

  name           = "${local.project_name}-app-${each.key}"
  log_group_name = module.compute.log_group_name
  pattern        = each.value

  metric_transformation {
    name      = each.key
    namespace = local.app_metrics_namespace
    value     = "1"
    # 0 en cada evento de log que no coincide: la serie queda continua y los
    # ratios no se cortan cuando no hay errores.
    default_value = "0"
    unit          = "Count"
  }
}

# ================================================================ ALARMAS (violacion de SLO)

# SLO 1 - Disponibilidad: tasa de 5xx generados por la app (target) sobre el total.
# FILL(err,0): sin 5xx CloudWatch no publica el metric -> se trata como 0.
# Si hay menos de alarm_min_requests peticiones en el periodo, no se evalua (0).
resource "aws_cloudwatch_metric_alarm" "slo_availability" {
  alarm_name        = "${local.project_name}-slo-availability-5xx-rate"
  alarm_description = "SLO disponibilidad ${var.slo_availability_target}% (ventana ${var.slo_window_days}d): la tasa de 5xx del target group supera el error budget de ${local.error_budget_pct}%."

  comparison_operator = "GreaterThanThreshold"
  threshold           = local.error_budget_pct
  evaluation_periods  = local.alarm_evaluation_periods
  datapoints_to_alarm = local.alarm_datapoints_to_alarm
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  metric_query {
    id          = "rate"
    expression  = "IF(req >= ${local.alarm_min_requests}, 100 * FILL(err, 0) / req, 0)"
    label       = "Tasa de 5xx (%)"
    return_data = true
  }

  metric_query {
    id = "req"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      period      = local.alarm_period_seconds
      stat        = "Sum"
      dimensions = {
        LoadBalancer = module.compute.alb_arn_suffix
        TargetGroup  = module.compute.target_group_arn_suffix
      }
    }
  }

  metric_query {
    id = "err"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      period      = local.alarm_period_seconds
      stat        = "Sum"
      dimensions = {
        LoadBalancer = module.compute.alb_arn_suffix
        TargetGroup  = module.compute.target_group_arn_suffix
      }
    }
  }
}

# SLO 2 - Latencia: p95 de TargetResponseTime.
resource "aws_cloudwatch_metric_alarm" "slo_latency" {
  alarm_name        = "${local.project_name}-slo-latency-p95"
  alarm_description = "SLO latencia: p95 de TargetResponseTime > ${var.slo_latency_p95_seconds}s."

  namespace          = "AWS/ApplicationELB"
  metric_name        = "TargetResponseTime"
  extended_statistic = "p95"
  period             = local.alarm_period_seconds
  dimensions = {
    LoadBalancer = module.compute.alb_arn_suffix
    TargetGroup  = module.compute.target_group_arn_suffix
  }

  comparison_operator = "GreaterThanThreshold"
  threshold           = var.slo_latency_p95_seconds
  evaluation_periods  = local.alarm_evaluation_periods
  datapoints_to_alarm = local.alarm_datapoints_to_alarm
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

# Complementaria - Hosts no saludables en el target group.
resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  alarm_name        = "${local.project_name}-unhealthy-hosts"
  alarm_description = "Al menos un target no saludable en el target group (el health check /rest/health falla)."

  namespace   = "AWS/ApplicationELB"
  metric_name = "UnHealthyHostCount"
  statistic   = "Maximum"
  period      = 60
  dimensions = {
    LoadBalancer = module.compute.alb_arn_suffix
    TargetGroup  = module.compute.target_group_arn_suffix
  }

  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

# ================================================================ DASHBOARD RED + USE
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = local.dashboard_name

  dashboard_body = jsonencode({
    widgets = [
      # ---- Fila RED
      {
        type = "text", x = 0, y = 0, width = 24, height = 1
        properties = {
          markdown = "## RED (Rate / Errors / Duration) - ALB y target group. SLO disponibilidad ${var.slo_availability_target}% | SLO latencia p95 <= ${var.slo_latency_p95_seconds}s | ventana ${var.slo_window_days}d"
        }
      },
      {
        type = "metric", x = 0, y = 1, width = 8, height = 6
        properties = {
          title   = "Rate - peticiones (RequestCount)"
          region  = local.region
          view    = "timeSeries"
          stat    = "Sum"
          period  = 60
          metrics = [concat(["AWS/ApplicationELB", "RequestCount"], local.alb_dims, [{ label = "ALB RequestCount" }])]
        }
      },
      {
        type = "metric", x = 8, y = 1, width = 8, height = 6
        properties = {
          title  = "Errors - 4xx / 5xx (ALB y target)"
          region = local.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          metrics = [
            concat(["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count"], local.tg_dims, [{ label = "Target 5xx" }]),
            concat(["AWS/ApplicationELB", "HTTPCode_Target_4XX_Count"], local.tg_dims, [{ label = "Target 4xx" }]),
            concat(["AWS/ApplicationELB", "HTTPCode_ELB_5XX_Count"], local.alb_dims, [{ label = "ALB 5xx" }]),
            concat(["AWS/ApplicationELB", "HTTPCode_ELB_4XX_Count"], local.alb_dims, [{ label = "ALB 4xx" }]),
          ]
        }
      },
      {
        type = "metric", x = 16, y = 1, width = 8, height = 6
        properties = {
          title  = "SLI disponibilidad - tasa de 5xx (%) vs error budget"
          region = local.region
          view   = "timeSeries"
          period = 300
          yAxis  = { left = { min = 0 } }
          metrics = [
            [{ expression = "IF(req >= ${local.alarm_min_requests}, 100 * FILL(err, 0) / req, 0)", label = "Tasa 5xx (%)", id = "rate" }],
            concat(["AWS/ApplicationELB", "RequestCount"], local.tg_dims, [{ id = "req", stat = "Sum", visible = false }]),
            concat(["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count"], local.tg_dims, [{ id = "err", stat = "Sum", visible = false }]),
          ]
          annotations = {
            horizontal = [{ label = "Error budget (${local.error_budget_pct}%)", value = local.error_budget_pct, color = "#d62728" }]
          }
        }
      },
      {
        type = "metric", x = 0, y = 7, width = 12, height = 6
        properties = {
          title  = "Duration - TargetResponseTime p50 / p95 / p99 (s)"
          region = local.region
          view   = "timeSeries"
          period = 60
          yAxis  = { left = { min = 0 } }
          metrics = [
            concat(["AWS/ApplicationELB", "TargetResponseTime"], local.tg_dims, [{ stat = "p50", label = "p50" }]),
            concat(["AWS/ApplicationELB", "TargetResponseTime"], local.tg_dims, [{ stat = "p95", label = "p95" }]),
            concat(["AWS/ApplicationELB", "TargetResponseTime"], local.tg_dims, [{ stat = "p99", label = "p99" }]),
          ]
          annotations = {
            horizontal = [{ label = "SLO p95 (${var.slo_latency_p95_seconds}s)", value = var.slo_latency_p95_seconds, color = "#d62728" }]
          }
        }
      },
      {
        type = "metric", x = 12, y = 7, width = 12, height = 6
        properties = {
          title  = "Salud - Healthy / UnHealthy hosts"
          region = local.region
          view   = "timeSeries"
          stat   = "Maximum"
          period = 60
          yAxis  = { left = { min = 0 } }
          metrics = [
            concat(["AWS/ApplicationELB", "HealthyHostCount"], local.tg_dims, [{ label = "Healthy" }]),
            concat(["AWS/ApplicationELB", "UnHealthyHostCount"], local.tg_dims, [{ label = "UnHealthy", color = "#d62728" }]),
          ]
        }
      },

      # ---- Fila USE (secundaria)
      {
        type       = "text", x = 0, y = 13, width = 24, height = 1
        properties = { markdown = "## USE (Utilization) - ECS service (Fargate) y RDS PostgreSQL" }
      },
      {
        type = "metric", x = 0, y = 14, width = 6, height = 6
        properties = {
          title   = "ECS - CPUUtilization (%)"
          region  = local.region
          view    = "timeSeries"
          stat    = "Average"
          period  = 60
          yAxis   = { left = { min = 0, max = 100 } }
          metrics = [concat(["AWS/ECS", "CPUUtilization"], local.ecs_dims)]
        }
      },
      {
        type = "metric", x = 6, y = 14, width = 6, height = 6
        properties = {
          title   = "ECS - MemoryUtilization (%)"
          region  = local.region
          view    = "timeSeries"
          stat    = "Average"
          period  = 60
          yAxis   = { left = { min = 0, max = 100 } }
          metrics = [concat(["AWS/ECS", "MemoryUtilization"], local.ecs_dims)]
        }
      },
      {
        type = "metric", x = 12, y = 14, width = 6, height = 6
        properties = {
          title   = "RDS - CPUUtilization (%)"
          region  = local.region
          view    = "timeSeries"
          stat    = "Average"
          period  = 60
          yAxis   = { left = { min = 0, max = 100 } }
          metrics = [concat(["AWS/RDS", "CPUUtilization"], local.rds_dims)]
        }
      },
      {
        type = "metric", x = 18, y = 14, width = 6, height = 6
        properties = {
          title   = "RDS - DatabaseConnections"
          region  = local.region
          view    = "timeSeries"
          stat    = "Average"
          period  = 60
          yAxis   = { left = { min = 0 } }
          metrics = [concat(["AWS/RDS", "DatabaseConnections"], local.rds_dims)]
        }
      },

      # ---- Logs
      {
        type = "log", x = 0, y = 20, width = 24, height = 6
        properties = {
          title  = "Logs recientes de Shlink (Logs Insights)"
          region = local.region
          view   = "table"
          query  = "SOURCE '${module.compute.log_group_name}' | fields @timestamp, @logStream, @message | sort @timestamp desc | limit 50"
        }
      },

      # ---- Metricas de aplicacion (metric filters sobre el access log de Shlink)
      {
        type       = "text", x = 0, y = 26, width = 24, height = 1
        properties = { markdown = "## Aplicacion - metricas custom de Shlink (namespace ${local.app_metrics_namespace}, derivadas de su access log)" }
      },
      {
        type = "metric", x = 0, y = 27, width = 8, height = 6
        properties = {
          title  = "Negocio - redirects, codigos invalidos y URLs creadas"
          region = local.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          metrics = [
            [local.app_metrics_namespace, "RedirectsExitosos", { label = "Redirects 30x" }],
            [local.app_metrics_namespace, "CodigosInvalidos", { label = "Codigos invalidos (404)" }],
            [local.app_metrics_namespace, "ShortUrlsCreadas", { label = "Short URLs creadas" }],
          ]
        }
      },
      {
        type = "metric", x = 8, y = 27, width = 8, height = 6
        properties = {
          title  = "Tasa de codigos invalidos (%) sobre peticiones a short URLs"
          region = local.region
          view   = "timeSeries"
          period = 300
          yAxis  = { left = { min = 0 } }
          metrics = [
            [{ expression = "IF((ok + inv) > 0, 100 * inv / (ok + inv), 0)", label = "Codigos invalidos (%)", id = "tasa" }],
            [local.app_metrics_namespace, "RedirectsExitosos", { id = "ok", stat = "Sum", visible = false }],
            [local.app_metrics_namespace, "CodigosInvalidos", { id = "inv", stat = "Sum", visible = false }],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 27, width = 8, height = 6
        properties = {
          title  = "Errores de la app - 5xx propios y errores internos de Shlink"
          region = local.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          yAxis  = { left = { min = 0 } }
          metrics = [
            [local.app_metrics_namespace, "Respuestas5xxApp", { label = "5xx (access log)", color = "#d62728" }],
            [local.app_metrics_namespace, "ErroresShlink", { label = "Shlink.ERROR+", color = "#ff7f0e" }],
          ]
        }
      },
    ]
  })
}

# ================================================================ LOGS INSIGHTS (consultas guardadas)
# Formato de log de Shlink (config/autoload/logger.global.php):
#   [%datetime%] [<request_id>] %channel%.%level_name% - %message%
# (LOGS_FORMAT=console por defecto). Verificado en produccion: el servidor de la
# imagen la envuelve como  time=... level=INFO msg="<linea de Shlink>" logger=server
# por eso el regex no se ancla al inicio (^) y el mensaje termina en la comilla.
locals {
  insights_parse = "parse @message /\\[(?<log_ts>[^\\]]*)\\] \\[(?<request_id>[^\\]]*)\\] (?<channel>[^.\\s]+)\\.(?<level>\\w+) - (?<msg>[^\"]*)/"
}

resource "aws_cloudwatch_query_definition" "by_request_id" {
  name            = "${local.project_name}/buscar-por-request-id"
  log_group_names = [module.compute.log_group_name]

  # Sustituir REQUEST_ID_AQUI por el valor (cabecera X-Request-Id si la respuesta la trae)
  # y ajustar el rango de tiempo al de la grafica del dashboard.
  query_string = <<-EOT
    fields @timestamp, @logStream, @message
    | filter @message like /REQUEST_ID_AQUI/
    | sort @timestamp asc
    | limit 200
  EOT
}

resource "aws_cloudwatch_query_definition" "errors" {
  name            = "${local.project_name}/errores-y-warnings"
  log_group_names = [module.compute.log_group_name]

  query_string = <<-EOT
    fields @timestamp, @logStream, @message
    | filter @message like /(?i)(error|critical|alert|emergency|warning|exception)/
    | sort @timestamp desc
    | limit 100
  EOT
}

resource "aws_cloudwatch_query_definition" "parsed_by_level" {
  name            = "${local.project_name}/parseado-request-id-nivel"
  log_group_names = [module.compute.log_group_name]

  query_string = <<-EOT
    fields @timestamp, @message
    | ${local.insights_parse}
    | display @timestamp, request_id, channel, level, msg
    | sort @timestamp desc
    | limit 100
  EOT
}

resource "aws_cloudwatch_query_definition" "volume_over_time" {
  name            = "${local.project_name}/volumen-por-minuto-y-nivel"
  log_group_names = [module.compute.log_group_name]

  # Para correlacionar con el pico de RequestCount/5xx del dashboard: usar el mismo
  # rango de tiempo y comparar los intervalos de 1 minuto.
  query_string = <<-EOT
    fields @timestamp, @message
    | ${local.insights_parse}
    | stats count(*) as eventos by bin(1m), level
    | sort bin(1m) asc
  EOT
}

resource "aws_cloudwatch_query_definition" "timeline_window" {
  name            = "${local.project_name}/linea-de-tiempo-ventana-incidente"
  log_group_names = [module.compute.log_group_name]

  # Todos los eventos del rango seleccionado (el de la alarma), en orden cronologico.
  query_string = <<-EOT
    fields @timestamp, @logStream, @message
    | sort @timestamp asc
    | limit 500
  EOT
}
