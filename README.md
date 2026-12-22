# RunPod vLLM + Tailscale Deployment

Deploy an OpenAI-compatible [vLLM](https://docs.vllm.ai/) server on RunPod with **zero public ports**, private **Tailscale MagicDNS HTTPS** (`https://<hostname>.<tailnet>.ts.net/v1`), **Tailscale SSH** (`ssh root@<hostname>`), an auto-generated Bearer API key, and selectable coding/reasoning model presets.

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/downloads) >= 1.10 (required for S3 native state locking via `use_lockfile`)
- [pass](https://www.passwordstore.org/) with the following entries:
  - `pass apikey/runpod` — required RunPod API key
  - `pass tailscale/auth_key` — required Tailscale OAuth client secret (`tskey-client-...`) or ephemeral auth key (`tskey-auth-...`)
  - `pass apikey/huggingface` — optional Hugging Face token (for gated models or faster downloads)
  - `pass telegram/bot_token` — optional Telegram bot token for pod-ready notifications
  - `pass telegram/chat_id` — optional Telegram chat or channel ID for pod-ready notifications
- AWS credentials with access to the S3 backend bucket `terraform-state-421427265342-ap-southeast-1-runpod`
- A Tailscale tailnet with **MagicDNS** and **HTTPS Certificates** enabled (required for `tailscale serve`)

## Structure

```
.
├── .github/
│   └── workflows/
│       └── runpod-pod.yml  # Manual GitHub Actions deployment workflow
├── scripts/
│   └── startup.sh          # Container startup: Tailscale + vLLM + Telegram notify
├── Makefile                # Local Terraform entry points with pass secret loading
├── runpod.tf               # GPU pod, model presets, secrets, and outputs
└── variables.tf            # Terraform variables and validations
```

## How It Works

1. Terraform provisions a `runpod_pod` running the pinned image `vllm/vllm-openai:v0.35.0` with `ports = []` (no public HTTP or SSH ports) and a 120 GB persistent volume mounted at `/workspace`.
2. Terraform overrides the container `ENTRYPOINT` using RunPod v2's JSON `args` format to run [`scripts/startup.sh`](./scripts/startup.sh).
3. On boot, `scripts/startup.sh`:
   - Downloads and caches static Tailscale `1.106.6` binaries under `/workspace/tailscale/bin`.
   - Starts `tailscaled` in userspace networking mode, authenticates to your tailnet with `--ssh` and `--accept-routes=false`, and configures `tailscale serve --bg http://127.0.0.1:8000`.
   - Starts `vllm serve` bound **only** to `127.0.0.1:8000`, protected by a 32-character auto-generated Bearer API key (`random_password.vllm_api_key`).
   - Polls `http://127.0.0.1:8000/v1/models` (up to 30 minutes for initial Hugging Face downloads and CUDA graph compilation), then sends a Telegram message with the live MagicDNS URL, API key, model, context length, and SSH command.
   - Traps `SIGTERM`/`SIGINT` to forward shutdown to vLLM and run `tailscale logout` so ephemeral nodes disappear immediately on `terraform destroy`.

## Commands

```bash
make init           # terraform init
make fmt            # terraform fmt -recursive
make validate       # terraform validate
make plan           # preview changes
make apply          # deploy pod
make output         # show Terraform outputs (JSON, including sensitive values)
make destroy        # tear down pod
```

## Tailscale Setup

1. Open the **DNS** tab in the [Tailscale Admin Console](https://login.tailscale.com/admin/dns) and enable:
   - **MagicDNS**
   - **HTTPS Certificates** (required so `tailscale serve` can terminate TLS at `https://<hostname>.<tailnet>.ts.net/v1`)
2. Create credentials using one of the two supported methods:

### Option A: OAuth Client Secret (Recommended)

OAuth client secrets do not expire every 90 days and automatically register ephemeral, pre-authorized nodes.

1. In your tailnet **Access Controls**, define a tag such as `tag:runpod` and configure `tagOwners` (and allow `ssh` to `tag:runpod` if desired).
2. In **Settings → OAuth clients**, create a client with scopes:
   - `devices:core` (write)
   - `auth_keys:write` (write)
   Assign tag `tag:runpod`.
3. Store the generated `tskey-client-...` secret in `pass`:
   ```bash
   pass insert tailscale/auth_key
   ```
   When `TS_AUTHKEY` starts with `tskey-client-`, `scripts/startup.sh` automatically appends `?ephemeral=true&preauthorized=true` (if query parameters are not already present) and defaults `TS_TAGS` to `tag:runpod` when `tailscale_tags` is empty.

### Option B: Standard Ephemeral Auth Key

1. In **Settings → Keys**, generate a **Reusable**, **Ephemeral** auth key (`tskey-auth-...`).
2. Store it in `pass tailscale/auth_key`.
3. Optionally set `tailscale_tags` (e.g. `tag:runpod`) if your tailnet ACLs expect tagged nodes.

## Model Presets

Select a preset with `model_preset` (default: `qwen3-coder-next`):

| Preset | Hugging Face Model ID | Default Context | Extra vLLM Flags |
|--------|-----------------------|-----------------|------------------|
| `qwen3-coder-next` (default) | `qtum/Qwen3-Coder-Next-AWQ` | `65536` | `--enable-auto-tool-choice --tool-call-parser qwen3_coder` |
| `devstral-small-2` | `mistralai/Devstral-Small-2-24B-Instruct-2512` | `65536` | `--enable-auto-tool-choice --tool-call-parser mistral` |
| `gemma-4-31b` | `google/gemma-4-31B-it` | `32768` | `--enable-auto-tool-choice --tool-call-parser gemma4 --reasoning-parser gemma4` |
| `qwen3.5-27b` | `Qwen/Qwen3.5-27B` | `65536` | `--enable-auto-tool-choice --tool-call-parser qwen3_coder --reasoning-parser qwen3` |

### Switching Models or Overriding Settings

```bash
# Switch preset
TF_VAR_model_preset=devstral-small-2 make apply

# Override context length or pass extra vLLM flags
TF_VAR_model_preset=gemma-4-31b TF_VAR_max_model_len=65536 make apply
TF_VAR_vllm_extra_args="--max-num-seqs 4" make apply

# Serve any custom Hugging Face model (replaces preset model_id, served_model_name, and default extra_args)
TF_VAR_custom_model_id="Qwen/Qwen2.5-Coder-32B-Instruct" \
TF_VAR_max_model_len=32768 \
TF_VAR_vllm_extra_args="--enable-auto-tool-choice --tool-call-parser hermes" \
make apply
```

> **Note:** `qtum/Qwen3-Coder-Next-AWQ` uses `compressed-tensors` W4A16 format; do **not** pass `--quantization awq` — vLLM auto-detects the format from `config.json`.

## Client Configuration

Read the generated API key locally (or grab it from the Telegram notification):

```bash
API_KEY="$(terraform output -raw vllm_api_key)"
BASE_URL="https://runpod-vllm.<your-tailnet>.ts.net/v1"
```

### `curl`

```bash
curl -sS "${BASE_URL}/chat/completions" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "qwen3-coder-next",
    "messages": [{"role": "user", "content": "Write a quick hello world in Rust."}]
  }'
```

### OpenAI Python SDK

```python
from openai import OpenAI

client = OpenAI(base_url="https://runpod-vllm.<your-tailnet>.ts.net/v1", api_key="<vllm_api_key>")
resp = client.chat.completions.create(
    model="qwen3-coder-next",
    messages=[{"role": "user", "content": "Hello!"}],
)
print(resp.choices[0].message.content)
```

### `opencode`

Configure a custom OpenAI-compatible provider pointing to `https://runpod-vllm.<your-tailnet>.ts.net/v1`, set the Bearer API key from `terraform output -raw vllm_api_key`, and use the active `served_model_name` (e.g. `qwen3-coder-next`).

### Tailscale SSH

```bash
ssh root@runpod-vllm
```

## Telegram Notifications

If `telegram_bot_token` and `telegram_chat_id` are set, `scripts/startup.sh` sends a message once vLLM passes its local `/v1/models` health check containing:

- pod name and RunPod pod ID
- private Tailscale OpenAI API URL (`https://<hostname>.<tailnet>.ts.net/v1`)
- served model name and Hugging Face model ID
- configured `max_model_len`
- Bearer API key
- Tailscale SSH command

To configure locally, store `telegram/bot_token` and `telegram/chat_id` in `pass`. A Telegram failure logs a warning without crashing vLLM.

## GitHub Actions

Manual deployment is available via [`.github/workflows/runpod-pod.yml`](./.github/workflows/runpod-pod.yml).

Required repository secrets:

- `AWS_ROLE_TO_ASSUME` — IAM role ARN assumed via GitHub OIDC
- `RUNPOD_API_KEY` — RunPod API key
- `TAILSCALE_AUTH_KEY` — Tailscale OAuth client secret (`tskey-client-...`) or auth key (`tskey-auth-...`)
- `TELEGRAM_BOT_TOKEN` — Telegram bot token (required on `apply`)
- `TELEGRAM_CHAT_ID` — Telegram chat/channel ID (required on `apply`)

Optional repository secrets:

- `HF_TOKEN` — Hugging Face token for gated models or faster downloads

Workflow inputs (`workflow_dispatch`, 9 inputs):

- `action` (`plan`, `apply`, `destroy`)
- `model_preset` (`qwen3-coder-next`, `devstral-small-2`, `gemma-4-31b`, `qwen3.5-27b`)
- `custom_model_id` (optional override)
- `max_model_len` (`0` = preset default)
- `vllm_image_name` (default `vllm/vllm-openai:v0.35.0`)
- `gpu_type_id` (default `NVIDIA A100-SXM4-80GB`)
- `cloud` (`COMMUNITY` or `SECURE`)
- `tailscale_hostname` (default `runpod-vllm`)
- `tailscale_tags` (optional comma-separated tags)

`apply` and `destroy` run inside the protected `runpod-production` GitHub Environment.

## Terraform Backend

Terraform state is stored in S3 with native locking (`use_lockfile = true`) and server-side encryption:

- Bucket: `terraform-state-421427265342-ap-southeast-1-runpod`
- Key: `runpod/terraform.tfstate`
- Region: `ap-southeast-1`

Example local AWS check:

```bash
aws-vault exec toanvvsg -- aws sts get-caller-identity
```

## Upgrade Note (Ollama to vLLM + Tailscale)

This overhaul replaces the previous Ollama pod resource (`runpod_pod.gemma4_ollama` and `null_resource.setup`) with `runpod_pod.vllm`. If you have a live Ollama pod managed in state, run `terraform destroy` from the previous revision before running `terraform apply` on this branch so no orphaned pod continues billing.

## Security

- **Zero public ports**: `ports = []` on RunPod, and `vllm serve` binds strictly to `127.0.0.1:8000`.
- **Private transport**: Access is restricted to your Tailscale tailnet via `tailscale serve` (HTTPS) and Tailscale SSH.
- **API authentication**: Every request requires the auto-generated 32-character Bearer key (`vllm_api_key`).
- **Secret handling**: `scripts/startup.sh` never echoes secret env vars to container logs, and sensitive Terraform outputs (`pod_id`, `vllm_api_key`) are hidden from CI logs. State is stored encrypted in S3.

## Cost

| Deployment | GPU | Cost | Scaling |
|------------|-----|------|---------|
| Pod (vLLM + Tailscale) | A100 80GB Community | On-demand (reported in `pod_cost_per_hour`) | Always on |

RunPod bills on-demand pods per second. The pod uses an inline `persistent_volume` (`volume_size_gb`, default `120` GB) mounted at `/workspace` so `terraform destroy` cleans up all billable resources and avoids idle volume fees.
