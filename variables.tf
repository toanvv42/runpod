variable "runpod_api_key" {
  type      = string
  sensitive = true
}

variable "tailscale_auth_key" {
  type        = string
  sensitive   = true
  description = "Tailscale OAuth client secret (tskey-client-...) or ephemeral auth key (tskey-auth-...)"

  validation {
    condition     = length(trimspace(var.tailscale_auth_key)) > 0
    error_message = "tailscale_auth_key must be a non-empty string."
  }
}

variable "tailscale_hostname" {
  type        = string
  default     = "runpod-vllm"
  description = "Tailscale MagicDNS hostname for the RunPod pod"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{0,62}$", var.tailscale_hostname))
    error_message = "tailscale_hostname must start with a lowercase alphanumeric character and contain only lowercase letters, digits, and hyphens (max 63 chars)."
  }
}

variable "tailscale_tags" {
  type        = string
  default     = ""
  description = "Optional comma-separated Tailscale ACL tags (e.g. tag:runpod). Defaults to tag:runpod automatically for OAuth client secrets."

  validation {
    condition     = can(regex("^$|^tag:[a-zA-Z0-9][a-zA-Z0-9_-]*(,tag:[a-zA-Z0-9][a-zA-Z0-9_-]*)*$", var.tailscale_tags))
    error_message = "tailscale_tags must be empty or a comma-separated list of tags starting with \"tag:\"."
  }
}

variable "tailscale_version" {
  type        = string
  default     = "1.106.6"
  description = "Pinned static Tailscale binary version to download and cache under /workspace/tailscale/bin"

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.tailscale_version))
    error_message = "tailscale_version must match semver format X.Y.Z (e.g. 1.106.6)."
  }
}

variable "model_preset" {
  type        = string
  default     = "qwen3-coder-next"
  description = "Verified coding/reasoning model preset to serve with vLLM"

  validation {
    condition     = contains(["qwen3-coder-next", "devstral-small-2", "gemma-4-31b", "qwen3.5-27b"], var.model_preset)
    error_message = "model_preset must be one of: qwen3-coder-next, devstral-small-2, gemma-4-31b, qwen3.5-27b."
  }
}

variable "custom_model_id" {
  type        = string
  default     = ""
  description = "Optional Hugging Face repo ID override. When non-empty, replaces model_preset's model_id, served_model_name, and default extra_args."

  validation {
    condition     = can(regex("^$|^[a-zA-Z0-9][a-zA-Z0-9._/-]*$", var.custom_model_id))
    error_message = "custom_model_id must be empty or a valid Hugging Face repository ID containing only alphanumeric characters, dots, underscores, slashes, and hyphens."
  }
}

variable "vllm_image_name" {
  type        = string
  default     = "vllm/vllm-openai:v0.35.0"
  description = "Pinned Docker image for vLLM OpenAI-compatible server"

  validation {
    condition     = can(regex("^[a-zA-Z0-9][a-zA-Z0-9._:/@-]*$", var.vllm_image_name))
    error_message = "vllm_image_name must be non-empty and contain only letters, digits, dots, underscores, colons, slashes, at signs, and hyphens, starting with an alphanumeric character."
  }
}

variable "vllm_extra_args" {
  type        = string
  default     = ""
  description = "Optional extra CLI flags appended to vllm serve"
}

variable "max_model_len" {
  type        = number
  default     = 0
  description = "Maximum context length for vLLM (0 uses the selected preset's default_max_model_len)"

  validation {
    condition     = (var.max_model_len == 0 || var.max_model_len >= 1024) && floor(var.max_model_len) == var.max_model_len
    error_message = "max_model_len must be 0 (preset default) or an integer >= 1024."
  }
}

variable "gpu_memory_utilization" {
  type        = number
  default     = 0.92
  description = "Fraction of GPU memory allocated by vLLM (0.5 to 0.98)"

  validation {
    condition     = var.gpu_memory_utilization >= 0.5 && var.gpu_memory_utilization <= 0.98
    error_message = "gpu_memory_utilization must be between 0.5 and 0.98."
  }
}

variable "gpu_type_id" {
  type        = string
  default     = "NVIDIA A100-SXM4-80GB"
  description = "RunPod GPU type ID for the vLLM pod (e.g. NVIDIA A100-SXM4-80GB)"

  validation {
    condition     = length(trimspace(var.gpu_type_id)) > 0
    error_message = "gpu_type_id must be a non-empty string."
  }
}

variable "cloud" {
  type        = string
  default     = "COMMUNITY"
  description = "RunPod cloud tier for the pod (COMMUNITY or SECURE)"

  validation {
    condition     = contains(["SECURE", "COMMUNITY"], var.cloud)
    error_message = "cloud must be either \"SECURE\" or \"COMMUNITY\"."
  }
}

variable "volume_size_gb" {
  type        = number
  default     = 120
  description = "Size of the persistent volume mounted at /workspace in GB"

  validation {
    condition     = var.volume_size_gb >= 20 && floor(var.volume_size_gb) == var.volume_size_gb
    error_message = "volume_size_gb must be an integer >= 20."
  }
}

variable "hf_token" {
  type        = string
  default     = ""
  sensitive   = true
  description = "Optional Hugging Face token for gated models or faster downloads"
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
