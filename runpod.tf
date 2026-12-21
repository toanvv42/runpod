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
    null = {
      source  = "hashicorp/null"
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

locals {
  ollama_base_url   = "https://${runpod_pod.gemma4_ollama.id}-11434.proxy.runpod.net"
  ollama_native_url = "${local.ollama_base_url}/api"
  ollama_openai_url = "${local.ollama_base_url}/v1"
  model             = var.ollama_model
}

resource "runpod_pod" "gemma4_ollama" {
  name           = "gemma4-ollama-${random_id.pod_suffix.hex}"
  image          = var.ollama_image_name
  gpu_type_id    = var.gpu_type_id
  gpu_count      = 1
  cloud          = var.cloud
  desired_state  = "RUNNING"
  wait_for_ready = true

  ports = [
    "11434/http",
    "22/tcp"
  ]

  env = {
    OLLAMA_MODELS  = "/workspace/ollama"
    OLLAMA_NUM_CTX = "131072"
  }

  persistent_volume = {
    size = 100
    path = "/workspace"
  }
}

# Wait for Ollama to be ready, then pull and smoke-test the model
resource "null_resource" "setup" {
  depends_on = [runpod_pod.gemma4_ollama]

  triggers = {
    pod_id = runpod_pod.gemma4_ollama.id
    model  = local.model
  }

  # Wait for Ollama to respond
  provisioner "local-exec" {
    interpreter = ["bash", "-euo", "pipefail", "-c"]

    environment = {
      OLLAMA_BASE_URL = local.ollama_base_url
    }

    command = <<-EOT
      echo "Waiting for Ollama to be ready..."
      for i in $(seq 1 60); do
        if curl -fsS --max-time 5 "$${OLLAMA_BASE_URL}/api/tags" > /dev/null 2>&1; then
          echo "Ollama is ready!"
          exit 0
        fi
        echo "Attempt $i/60 - waiting 5s..."
        sleep 5
      done
      echo "Ollama did not become ready after 60 attempts." >&2
      exit 1
    EOT
  }

  # Pull the model
  provisioner "local-exec" {
    interpreter = ["bash", "-euo", "pipefail", "-c"]

    environment = {
      OLLAMA_BASE_URL = local.ollama_base_url
      MODEL           = local.model
    }

    command = <<-EOT
      echo "Pulling $${MODEL}..."
      PAYLOAD=$(jq -n --arg name "$${MODEL}" '{name: $name, stream: true}')
      RESPONSE=$(mktemp)
      trap 'rm -f "$${RESPONSE}"' EXIT
      curl -fsS --max-time 900 \
        -H "Content-Type: application/json" \
        -X POST "$${OLLAMA_BASE_URL}/api/pull" \
        -d "$${PAYLOAD}" \
        -o "$${RESPONSE}"
      if jq -e -s 'any(.[]; has("error") and .error != null and .error != "")' "$${RESPONSE}" > /dev/null; then
        echo "Model pull returned an error:" >&2
        jq -c 'select(has("error") and .error != null and .error != "")' "$${RESPONSE}" >&2
        exit 1
      fi
      if ! jq -e -s 'any(.[]; .status == "success")' "$${RESPONSE}" > /dev/null; then
        echo "Model pull did not report success." >&2
        tail -n 20 "$${RESPONSE}" >&2
        exit 1
      fi
      echo "Model pull complete."
    EOT
  }

  # Smoke test the base endpoint response and installed model after the pull completes.
  provisioner "local-exec" {
    interpreter = ["bash", "-euo", "pipefail", "-c"]

    environment = {
      OLLAMA_BASE_URL = local.ollama_base_url
      MODEL           = local.model
    }

    command = <<-EOT
      echo "Smoke testing endpoint and installed model..."
      if [[ "$${MODEL}" == *:* ]]; then
        EXPECTED_MODEL="$${MODEL}"
      else
        EXPECTED_MODEL="$${MODEL}:latest"
      fi
      for i in $(seq 1 30); do
        RESP=$(curl -fsS --max-time 10 "$${OLLAMA_BASE_URL}/" || true)
        TAGS=$(curl -fsS --max-time 10 "$${OLLAMA_BASE_URL}/api/tags" || true)
        if grep -q "Ollama is running" <<< "$${RESP}" && \
          printf '%s' "$${TAGS}" | jq -e --arg model "$${MODEL}" --arg expected "$${EXPECTED_MODEL}" \
            '(.models // []) | any(.name == $model or .name == $expected or .model == $model or .model == $expected)' \
            > /dev/null 2>&1; then
          echo "Smoke test passed!"
          exit 0
        fi
        echo "Attempt $i/30 - endpoint or model not ready, waiting 10s..."
        sleep 10
      done
      echo "Smoke test failed after retries." >&2
      exit 1
    EOT
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-euo", "pipefail", "-c"]

    environment = {
      TELEGRAM_BOT_TOKEN = var.telegram_bot_token
      TELEGRAM_CHAT_ID   = var.telegram_chat_id
      POD_ID             = runpod_pod.gemma4_ollama.id
      POD_COST           = try(format("$%.2f/hr", runpod_pod.gemma4_ollama.cost), "unknown")
      OLLAMA_NATIVE_API  = local.ollama_native_url
      OLLAMA_OPENAI_API  = local.ollama_openai_url
      MODEL              = local.model
    }

    command = <<-EOT
      if [ -z "$${TELEGRAM_BOT_TOKEN}" ] || [ -z "$${TELEGRAM_CHAT_ID}" ]; then
        echo "Telegram notification skipped: token or chat id not set."
        exit 0
      fi

      MESSAGE=$(printf 'RunPod Ollama is ready\nPod ID: %s\nNative API: %s\nOpenAI API (experimental): %s\nModel: %s\nCost: %s\n' \
        "$${POD_ID}" "$${OLLAMA_NATIVE_API}" "$${OLLAMA_OPENAI_API}" "$${MODEL}" "$${POD_COST}")

      if ! printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$${TELEGRAM_BOT_TOKEN}" | \
        curl -fsS --max-time 30 --config - \
          -X POST \
          --data-urlencode "chat_id=$${TELEGRAM_CHAT_ID}" \
          --data-urlencode "text=$${MESSAGE}" \
          --data-urlencode "disable_web_page_preview=true" \
          > /dev/null; then
        echo "Telegram notification failed." >&2
        exit 1
      fi
      echo "Telegram notification sent."
    EOT
  }
}

# Outputs
output "pod_id" {
  value     = runpod_pod.gemma4_ollama.id
  sensitive = true
}

output "ollama_native_api" {
  value     = local.ollama_native_url
  sensitive = true
}

output "ollama_openai_api_experimental" {
  value     = local.ollama_openai_url
  sensitive = true
}

output "pod_cost_per_hour" {
  value       = runpod_pod.gemma4_ollama.cost
  description = "Current pod cost in USD per hour"
}
