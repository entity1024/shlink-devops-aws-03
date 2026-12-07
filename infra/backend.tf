terraform {
  backend "s3" {
    bucket       = "shlink-devops-tfstate-692278589851"
    key          = "prod/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}