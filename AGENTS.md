# Repository Guidelines

## Project Structure & Module Organization
This repository provisions RunPod deployments with Terraform.

- [`runpod.tf`](./runpod.tf) and [`variables.tf`](./variables.tf) define the GPU pod deployment for vLLM + Tailscale (zero public ports) and selectable model presets.
- [`scripts/startup.sh`](./scripts/startup.sh) is injected into the container via RunPod v2 JSON `args` to install/cache Tailscale, start `tailscale serve` + SSH, launch `vllm serve` on `127.0.0.1:8000`, poll readiness, and send an optional Telegram notification.
- [`Makefile`](./Makefile) is the main entry point for common Terraform commands.

Avoid editing generated Terraform state files (`terraform.tfstate`, backups) unless you are intentionally repairing state.

## Build, Test, and Development Commands

- `make init` initializes the root Terraform workspace.
- `make fmt` formats Terraform files recursively.
- `make validate` validates the Terraform configuration.
- `make plan` previews root pod changes.
- `make apply` deploys the root pod.
- `make output` prints root outputs (JSON, including sensitive values) such as `vllm_api_key`.
- `make destroy` tears down the root pod.

## Coding Style & Naming Conventions
Use Terraform/HCL formatting conventions: two-space indentation, aligned attribute blocks, and lowercase snake_case for variable and resource names. Keep shell scripts strict (`set -euo pipefail`) and never echo secrets to stdout or stderr. Run `terraform fmt -recursive` before committing changes to `.tf` files.

## Testing Guidelines
There is no separate unit test suite in this repository. Validate changes with:

- `terraform fmt -check -recursive`
- `terraform validate`
- `terraform plan`
- `bash -n scripts/startup.sh`

Treat a successful plan as the minimum review gate; deployment should only happen after reviewing the diff.

## Commit & Pull Request Guidelines
Use short, imperative commit messages such as `Add pod endpoint output`. For pull requests, include:

- a brief description of the deployment change,
- the commands run (`plan`, `apply`, etc.),
- any RunPod or Tailscale prerequisites,
- screenshots or copied output only when they help verify the result.

## Security & Configuration Tips
Secrets are read from `pass` and exposed through environment variables (`TF_VAR_runpod_api_key`, `TF_VAR_tailscale_auth_key`, optional `TF_VAR_hf_token`, `TF_VAR_telegram_bot_token`, `TF_VAR_telegram_chat_id`). Do not hardcode API keys or Tailscale auth keys in Terraform files or shell scripts.
