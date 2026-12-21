variable "runpod_api_key" {
  type      = string
  sensitive = true
}

variable "ollama_model" {
  type        = string
  default     = "gemma4:31b"
  description = "Ollama model tag to pull (e.g. gemma4:31b, gemma4:26b)"

  validation {
    condition     = can(regex("^[a-zA-Z0-9][a-zA-Z0-9._:/-]*$", var.ollama_model))
    error_message = "ollama_model must be non-empty and contain only letters, digits, dots, underscores, colons, slashes, and hyphens, starting with an alphanumeric character."
  }
}

variable "ollama_image_name" {
  type        = string
  default     = "ollama/ollama:latest"
  description = "Container image for the Ollama pod. Override this to pin a specific Ollama version or use a custom compatibility wrapper image."

  validation {
    condition     = can(regex("^[a-zA-Z0-9][a-zA-Z0-9._:/@-]*$", var.ollama_image_name))
    error_message = "ollama_image_name must be non-empty and contain only letters, digits, dots, underscores, colons, slashes, at signs, and hyphens, starting with an alphanumeric character."
  }
}

variable "use_spot" {
  type        = bool
  default     = true
  description = "Use spot instances to reduce cost"
}

variable "telegram_bot_token" {
  type        = string
  default     = ""
  sensitive   = true
  description = "Optional Telegram bot token used to send the deployment notification"
}

variable "telegram_chat_id" {
  type        = string
  default     = ""
  sensitive   = true
  description = "Optional Telegram chat or channel ID used for the deployment notification"
}
