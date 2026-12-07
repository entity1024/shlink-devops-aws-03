variable "project_name" {
  description = "Prefijo para nombrar los recursos."
  type        = string
}

variable "container_image" {
  description = "Tag de la imagen de Shlink replicada en ECR (ej. 5.1.9)."
  type        = string
}

# --- Red (outputs del modulo network) ---
variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "alb_security_group_id" {
  type = string
}

variable "app_security_group_id" {
  type = string
}

# --- Base de datos (recursos de database.tf en el root) ---
variable "db_host" {
  type = string
}

variable "db_port" {
  type = number
}

variable "db_name" {
  type = string
}

variable "db_user" {
  type = string
}

variable "database_password_secret_arn" {
  description = "ARN del secreto con la contrasena de RDS (se inyecta como DB_PASSWORD)."
  type        = string
}
