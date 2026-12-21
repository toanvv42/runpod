# RunPod Gemma 4 31B Deployment

Deploy Gemma 4 31B on RunPod as a GPU pod with Ollama.

## Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/downloads) >= 1.10 (required for S3 native state locking via `use_lockfile`)
- `curl` and `jq` (used by the Terraform `local-exec` provisioners to wait for Ollama, pull/smoke-test the model, and send Telegram notifications)
- [pass](https://www.passwordstore.org/) with the following entries:
  - `pass apikey/runpod` — RunPod API key
  - `pass telegram/bot_token` — optional Telegram bot token for deployment notifications
  - `pass telegram/chat_id` — optional Telegram chat or channel ID for deployment notifications
- AWS credentials with access to the S3 backend bucket `terraform-state-421427265342-ap-southeast-1-runpod`

## Structure

```
.
├── .github/
│   └── workflows/
│       └── runpod-pod.yml  # Manual GitHub Actions deployment workflow
├── docs/                   # Provider and API compatibility notes
├── Makefile                # All commands
├── runpod.tf               # GPU Pod deployment (Ollama)
└── variables.tf            # Pod variables
```

## GPU Pod (Ollama)

Always-on pod running Ollama on A100 80GB (`gpu_type_id`, defaulting to `NVIDIA A100-SXM4-80GB`) in the `COMMUNITY` cloud tier (`cloud`, accepting `COMMUNITY` or `SECURE`). Provisions via the official `runpod/runpod` Terraform provider (`~> 2.2`, REST API v2) with a pinned default container image (`ollama/ollama:0.40.25`) and a 100 GB persistent volume mounted at `/workspace`. No auth — endpoint is open.

```bash
make init           # terraform init
make fmt            # terraform fmt -recursive
make validate       # terraform validate
make plan           # preview changes
make apply          # deploy pod
make output         # show Terraform outputs (JSON, including sensitive values)
make destroy        # tear down pod
```

After a successful `apply`, the pod endpoints and hourly cost are sent to Telegram if `telegram_bot_token` and `telegram_chat_id` are set. Terraform also exposes the pod ID, native Ollama API, and experimental OpenAI-compatible API as outputs marked `sensitive` so unauthenticated proxy URLs are not printed into public GitHub Actions logs, plus a non-sensitive `pod_cost_per_hour` output (USD/hr). Use `make output` or `terraform output -raw <name>` to read them locally; CI delivers them via Telegram.

### Endpoint Selection

Prefer the native Ollama API for direct integrations:

- Native Ollama API: `https://<pod-id>-11434.proxy.runpod.net/api`
- OpenAI-compatible API: `https://<pod-id>-11434.proxy.runpod.net/v1`

The OpenAI-compatible `/v1` endpoint should be treated as experimental. In testing with `gemma4:31b`, it may expose a non-standard `message.reasoning` field and can consume completion budget before producing `message.content`. Use `/api/chat` or `/api/generate` when you want the most predictable behavior from Ollama itself.

### Image Pinning

The Terraform variable `ollama_image_name` controls the deployed container image and defaults to the pinned release `ollama/ollama:0.40.25`:

```bash
TF_VAR_ollama_image_name=ollama/ollama:0.40.25 make apply
```

Override this variable to pin a specific Ollama release or to deploy a custom wrapper image if you want to put a compatibility proxy in front of the native Ollama server.

## Telegram Notifications

To receive the deployment result in a Telegram channel:

1. Create a Telegram bot with [@BotFather](https://t.me/BotFather).
1. Add the bot to a private channel and promote it to admin so it can post messages.
1. Store these secrets in `pass`:
   - `telegram/bot_token`
   - `telegram/chat_id`
1. Run `make apply` as usual.

The notification includes:

- pod ID
- native Ollama API endpoint
- OpenAI-compatible API endpoint (marked experimental)
- model name
- hourly pod cost (USD/hr, or `unknown` if unavailable)

If you prefer to use environment variables directly, export `TF_VAR_telegram_bot_token` and `TF_VAR_telegram_chat_id` before running Terraform.

## GitHub Actions

Manual deployment is available through [`.github/workflows/runpod-pod.yml`](./.github/workflows/runpod-pod.yml).

Set these repository secrets before running the workflow:

- `AWS_ROLE_TO_ASSUME` — IAM role ARN that GitHub Actions assumes with OIDC
- `RUNPOD_API_KEY` — RunPod API key used by the Terraform provider
- `TELEGRAM_BOT_TOKEN` — Telegram bot token used by Terraform to send the deployment message
- `TELEGRAM_CHAT_ID` — Telegram channel username or numeric chat ID for the message target

Then open the `RunPod Pod` workflow in GitHub Actions and choose one of:

- `plan`
- `apply`
- `destroy`

The workflow also accepts `ollama_model`, `ollama_image_name`, `gpu_type_id`, and `cloud` inputs, which map directly to the Terraform variables in this repo (replacing the retired `use_spot` input).

For `apply`, the workflow validates the Telegram secrets before assuming the AWS OIDC role so missing secrets fail fast, and sends the endpoint notification after the pod becomes ready.

GitHub Actions authenticates to AWS using OpenID Connect, so you no longer need long-lived AWS access key secrets in GitHub. You do need an IAM role in AWS that trusts `token.actions.githubusercontent.com` and is scoped to this repository.

`apply` and `destroy` use the protected GitHub Environment `runpod-production`. Configure required reviewers for that environment in GitHub before relying on those actions.

## Terraform Backend

Terraform state is stored in S3:

- Bucket: `terraform-state-421427265342-ap-southeast-1-runpod`
- Key: `runpod/terraform.tfstate`
- Region: `ap-southeast-1`

For local use, run Terraform with AWS credentials that can access that bucket, for example via `aws-vault exec`.

Example local AWS verification:

```bash
aws-vault exec toanvvsg -- aws sts get-caller-identity
```

Example OIDC role creation flow:

1. Create or confirm the GitHub OIDC provider exists in AWS.
2. Create an IAM role trusted by `token.actions.githubusercontent.com`.
3. Attach only the S3 and IAM permissions this Terraform stack needs.
4. Store the role ARN in GitHub as `AWS_ROLE_TO_ASSUME`.

## Provider Upgrade Note (1.x to 2.x)

This stack uses the official first-party `runpod/runpod` provider (`~> 2.2`, REST API v2) instead of the legacy community `decentralized-infrastructure/runpod` (`~> 1.0`) provider.

If you are upgrading an existing live pod managed in state by the 1.x provider, either:

- Run `terraform destroy` with the previous revision before upgrading, or
- Migrate the existing pod resource in state (`terraform state rm` + `terraform import`) following RunPod's `migrating-from-1-x` guide in the `runpod/terraform-provider-runpod` docs.

## Cost

| Deployment | GPU | Cost | Scaling |
|------------|-----|------|---------|
| Pod (Ollama) | A100 80GB Community | On-demand (varies by GPU/cloud; reported in `pod_cost_per_hour`) | Always on |

RunPod retired spot/interruptible pods in September 2026 (and the v2 provider removed `interruptible`), so `use_spot` has been removed and deployments run on-demand with per-second billing. The pod uses an inline `persistent_volume` so `terraform destroy` tears down all billable resources cleanly and avoids idle volume fees; if persistent model caching across pod recreations is desired in the future, consider moving the volume to a separately managed `runpod_network_volume` or `runpod_global_volume`.
