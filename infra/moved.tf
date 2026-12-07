# La version desplegada desde main tenia 4 modulos (network, database, compute,
# observability). network y compute siguen siendo modulos con los mismos
# nombres; database y observability pasaron al root. Estos bloques le dicen a
# Terraform que son los MISMOS recursos (solo cambia la direccion en el state),
# para que no los destruya y recree. Si el state esta vacio, no hacen nada.

# --- database ---
moved {
  from = module.database.random_password.database
  to   = random_password.database
}
moved {
  from = module.database.aws_secretsmanager_secret.database_password
  to   = aws_secretsmanager_secret.database_password
}
moved {
  from = module.database.aws_secretsmanager_secret_version.database_password
  to   = aws_secretsmanager_secret_version.database_password
}
moved {
  from = module.database.aws_db_subnet_group.main
  to   = aws_db_subnet_group.main
}
moved {
  from = module.database.aws_db_instance.main
  to   = aws_db_instance.main
}

# --- observability ---
moved {
  from = module.observability.aws_sns_topic.alerts
  to   = aws_sns_topic.alerts
}
moved {
  from = module.observability.aws_sns_topic_subscription.email
  to   = aws_sns_topic_subscription.email
}
moved {
  from = module.observability.aws_cloudwatch_metric_alarm.slo_availability
  to   = aws_cloudwatch_metric_alarm.slo_availability
}
moved {
  from = module.observability.aws_cloudwatch_metric_alarm.slo_latency
  to   = aws_cloudwatch_metric_alarm.slo_latency
}
moved {
  from = module.observability.aws_cloudwatch_metric_alarm.unhealthy_hosts
  to   = aws_cloudwatch_metric_alarm.unhealthy_hosts
}
moved {
  from = module.observability.aws_cloudwatch_dashboard.main
  to   = aws_cloudwatch_dashboard.main
}
moved {
  from = module.observability.aws_cloudwatch_query_definition.by_request_id
  to   = aws_cloudwatch_query_definition.by_request_id
}
moved {
  from = module.observability.aws_cloudwatch_query_definition.errors
  to   = aws_cloudwatch_query_definition.errors
}
moved {
  from = module.observability.aws_cloudwatch_query_definition.parsed_by_level
  to   = aws_cloudwatch_query_definition.parsed_by_level
}
moved {
  from = module.observability.aws_cloudwatch_query_definition.volume_over_time
  to   = aws_cloudwatch_query_definition.volume_over_time
}
moved {
  from = module.observability.aws_cloudwatch_query_definition.timeline_window
  to   = aws_cloudwatch_query_definition.timeline_window
}
