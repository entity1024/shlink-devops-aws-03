variable "container_image" {
  description = <<-EOT
    TAG de la imagen de Shlink en ECR (mismo tag que compose/docker-compose.yml: shlinkio/shlink:5.1.9).
    El apply se hace en DOS FASES porque la task definition necesita que la imagen exista en ECR:
      1) terraform apply -target=module.compute.aws_ecr_repository.shlink
      2) docker pull/tag/push de shlinkio/shlink:5.1.9 a <ecr_repository_url>:5.1.9
      3) terraform apply (completo)
  EOT
  type        = string
  default     = "5.1.9"
}

variable "allowed_cidr" {
  description = "CIDR con acceso HTTP al ALB. Restringelo a tu IP (ej. 203.0.113.10/32)."
  type        = string
}

variable "alert_email" {
  description = "Email para las alertas de CloudWatch (SNS). Vacio = sin suscripcion. No lo commitees: en CI llega del secret ALERT_EMAIL via TF_VAR_alert_email."
  type        = string
  default     = ""
  # Repo publico: el plan completo se publica en el resumen del job de deploy.
  # sensitive hace que Terraform muestre "(sensitive value)" en lugar del email.
  sensitive = true

  validation {
    condition     = var.alert_email == "" || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email debe estar vacio o ser un email valido."
  }
}

# SLI = indicador medido; SLO = objetivo sobre el SLI en una ventana;
# error budget = 100% - SLO (lo que se puede fallar sin incumplir el objetivo).
variable "slo_availability_target" {
  description = "SLO de disponibilidad en %. SLI: 100 * (1 - HTTPCode_Target_5XX_Count / RequestCount). Error budget = 100 - valor."
  type        = number
  default     = 99.5

  validation {
    condition     = var.slo_availability_target > 50 && var.slo_availability_target < 100
    error_message = "slo_availability_target debe estar entre 50 y 100 (exclusivo)."
  }
}

variable "slo_latency_p95_seconds" {
  description = "SLO de latencia: p95 de TargetResponseTime en segundos."
  type        = number
  default     = 0.5
}

variable "slo_window_days" {
  description = "Ventana del SLO en dias (informativa: se documenta y se muestra en el dashboard)."
  type        = number
  default     = 30
}
