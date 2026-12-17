variable "aws_region" {
  description = "AWS region for all resources"
  type        = string
  default     = "ap-southeast-2"
}

variable "project_name" {
  description = "Name prefix for all resources"
  type        = string
  default     = "sunsip-cloud"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of AZs to use (brief requires at least 2)"
  type        = number
  default     = 2
}

variable "service_ports" {
  description = "Container ports of the two microservices"
  type        = map(number)
  default = {
    city-experience = 4001
    user-collection = 4002
  }
}

variable "alert_email" {
  description = "Email that receives SNS alerts (deploy failures, scaling events). Owner confirms the AWS subscription email once."
  type        = string
  default     = "elena@kroupkin.com"
}

variable "openweather_api_key" {
  description = "OpenWeather API key injected into the city-experience task env (server-side only, never in the browser bundle). Value lives in terraform.tfvars (gitignored). Empty = the service serves its designed mock weather."
  type        = string
  default     = ""
}

# Phase 6-open-item fix (27 Oct): the city card IMAGE + LANDMARK chain gates on
# these env vars (imagegen.ts / landmark.ts). MISSING = the designed mock
# serves instead of the real generated image. Values live in terraform.tfvars
# (gitignored), extracted from the live app's .env by redirect — never printed.
variable "imagerouter_api_key" {
  description = "ImageRouter key - primary image generation (3/day free quota). Empty = image mock."
  type        = string
  default     = ""
  sensitive   = true
}

variable "openrouter_api_key" {
  description = "OpenRouter key - landmark/description text chain. Empty = text mock."
  type        = string
  default     = ""
  sensitive   = true
}

variable "openrouter_text_model" {
  description = "OpenRouter text model for landmark.ts. Empty = the code's default model applies."
  type        = string
  default     = ""
}

variable "cloudflare_api_key" {
  description = "Workers AI (flux-1-schnell) FALLBACK for image generation. Empty stays allowed: the .env carried no Cloudflare keys, so the fallback stays off (mock on ImageRouter failure) - documented tradeoff."
  type        = string
  default     = ""
  sensitive   = true
}

variable "cloudflare_account_id" {
  description = "Cloudflare account id paired with the fallback key above."
  type        = string
  default     = ""
}

# ── Application JWT signing secret (post-video hardening) ────────────────────
# The user-collection service signs session cookies with process.env.JWT_SECRET
# (services/user-collection/src/lib/auth.ts). With no value injected it silently
# falls back to a development string, so anyone holding the repository could
# forge a token - including one with isAdmin = true.
#
#   empty  → nothing is created, behaviour is identical to the recorded build
#   set    → an SSM SecureString is created and injected through the container
#            definition's `secrets` block instead of plain environment text
#
# Supply it in terraform.tfvars (gitignored), 32+ characters, e.g. the output of
#   openssl rand -base64 48
# Applying a new value registers a new task-definition revision, so every
# session cookie issued under the old secret becomes invalid - a clean rotation.
variable "jwt_secret" {
  description = "JWT signing secret for the user-collection service. Empty = pre-hardening behaviour (development fallback active)."
  type        = string
  default     = ""
  sensitive   = true

  validation {
    condition     = length(var.jwt_secret) < 1 || length(var.jwt_secret) >= 32
    error_message = "jwt_secret must be at least 32 characters, or left empty to keep the pre-hardening behaviour."
  }
}