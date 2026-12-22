terraform {
  required_version = ">= 1.10"

  backend "s3" {
    bucket       = "terraform-state-421427265342-ap-southeast-1-runpod"
    key          = "runpod/terraform.tfstate"
    region       = "ap-southeast-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    runpod = {
      source  = "runpod/runpod"
      version = "~> 2.2"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "runpod" {
  api_key = var.runpod_api_key
}

resource "random_id" "pod_suffix" {
  byte_length = 4
}

resource "random_password" "vllm_api_key" {
  length  = 32
  special = false
}

locals {
  model_presets = {
    "qwen3-coder-next" = {
      model_id              = "qtum/Qwen3-Coder-Next-AWQ"
      served_model_name     = "qwen3-coder-next"
      default_max_model_len = 65536
      extra_args            = "--enable-auto-tool-choice --tool-call-parser qwen3_coder"
    }
    "devstral-small-2" = {
      model_id              = "mistralai/Devstral-Small-2-24B-Instruct-2512"
      served_model_name     = "devstral-small-2"
      default_max_model_len = 65536
      extra_args            = "--enable-auto-tool-choice --tool-call-parser mistral"
    }
    "gemma-4-31b" = {
      model_id              = "google/gemma-4-31B-it"
      served_model_name     = "gemma-4-31b"
      default_max_model_len = 32768
      extra_args            = "--enable-auto-tool-choice --tool-call-parser gemma4 --reasoning-parser gemma4"
    }
    "qwen3.5-27b" = {
      model_id              = "Qwen/Qwen3.5-27B"
      served_model_name     = "qwen3.5-27b"
      default_max_model_len = 65536
      extra_args            = "--enable-auto-tool-choice --tool-call-parser qwen3_coder --reasoning-parser qwen3"
    }
  }

  selected_preset   = local.model_presets[var.model_preset]
  pod_name          = "vllm-${random_id.pod_suffix.hex}"
  model_id          = var.custom_model_id != "" ? var.custom_model_id : local.selected_preset.model_id
  served_model_name = var.custom_model_id != "" ? var.custom_model_id : local.selected_preset.served_model_name
  max_model_len     = var.max_model_len > 0 ? var.max_model_len : local.selected_preset.default_max_model_len
  vllm_extra_args   = trimspace(join(" ", compact([var.custom_model_id == "" ? local.selected_preset.extra_args : "", var.vllm_extra_args])))

  pod_env = merge(
    {
      HF_HOME                = "/workspace/hf-cache"
      VLLM_CACHE_ROOT        = "/workspace/vllm-cache"
      TAILSCALE_VERSION      = var.tailscale_version
      TS_AUTHKEY             = var.tailscale_auth_key
      TS_HOSTNAME            = var.tailscale_hostname
      TS_TAGS                = var.tailscale_tags
      MODEL_ID               = local.model_id
      SERVED_MODEL_NAME      = local.served_model_name
      MAX_MODEL_LEN          = tostring(local.max_model_len)
      GPU_MEMORY_UTILIZATION = tostring(var.gpu_memory_utilization)
      VLLM_EXTRA_ARGS        = local.vllm_extra_args
      VLLM_API_KEY           = random_password.vllm_api_key.result
      POD_NAME               = local.pod_name
    },
    var.hf_token != "" ? { HF_TOKEN = var.hf_token } : {},
    var.telegram_bot_token != "" ? { TELEGRAM_BOT_TOKEN = var.telegram_bot_token } : {},
    var.telegram_chat_id != "" ? { TELEGRAM_CHAT_ID = var.telegram_chat_id } : {}
  )
}

resource "runpod_pod" "vllm" {
  name           = local.pod_name
  image          = var.vllm_image_name
  gpu_type_id    = var.gpu_type_id
  gpu_count      = 1
  cloud          = var.cloud
  disk           = 30
  desired_state  = "RUNNING"
  wait_for_ready = true
  ports          = []
  env            = local.pod_env

  args = jsonencode({
    entrypoint = ["/bin/bash", "-c"]
    cmd        = [file("${path.module}/scripts/startup.sh")]
  })

  persistent_volume = {
    size = var.volume_size_gb
    path = "/workspace"
  }
}

# Outputs
output "pod_id" {
  value     = runpod_pod.vllm.id
  sensitive = true
}

output "vllm_api_key" {
  value       = random_password.vllm_api_key.result
  sensitive   = true
  description = "Bearer API key for the vLLM OpenAI-compatible endpoint"
}

output "tailscale_hostname" {
  value       = var.tailscale_hostname
  description = "Tailscale MagicDNS hostname (OpenAI endpoint: https://<hostname>.<tailnet>.ts.net/v1)"
}

output "model_id" {
  value       = local.model_id
  description = "Hugging Face model ID served by vLLM"
}

output "served_model_name" {
  value       = local.served_model_name
  description = "Model name exposed on the OpenAI-compatible /v1 API"
}

output "max_model_len" {
  value       = local.max_model_len
  description = "Configured vLLM maximum context length"
}

output "pod_cost_per_hour" {
  value       = runpod_pod.vllm.cost
  description = "Current pod cost in USD per hour"
}
