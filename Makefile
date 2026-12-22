AWS_REGION ?= ap-southeast-1
export AWS_REGION

define run_with_secrets
	@set -e; \
	if [ -z "$${TF_VAR_runpod_api_key+x}" ]; then TF_VAR_runpod_api_key="$$(pass apikey/runpod)"; export TF_VAR_runpod_api_key; fi; \
	if [ -z "$${TF_VAR_tailscale_auth_key+x}" ]; then TF_VAR_tailscale_auth_key="$$(pass tailscale/auth_key)"; export TF_VAR_tailscale_auth_key; fi; \
	if [ -z "$${TF_VAR_hf_token+x}" ]; then TF_VAR_hf_token="$$(pass apikey/huggingface 2>/dev/null || true)"; export TF_VAR_hf_token; fi; \
	if [ -z "$${TF_VAR_telegram_bot_token+x}" ]; then TF_VAR_telegram_bot_token="$$(pass telegram/bot_token 2>/dev/null || true)"; export TF_VAR_telegram_bot_token; fi; \
	if [ -z "$${TF_VAR_telegram_chat_id+x}" ]; then TF_VAR_telegram_chat_id="$$(pass telegram/chat_id 2>/dev/null || true)"; export TF_VAR_telegram_chat_id; fi; \
	terraform $(1)
endef

.PHONY: init fmt validate plan apply destroy output

.terraform/.init-done: runpod.tf variables.tf
	terraform init -input=false
	@mkdir -p .terraform
	@touch $@

init:
	terraform init -input=false
	@mkdir -p .terraform
	@touch .terraform/.init-done

fmt:
	terraform fmt -recursive

validate: .terraform/.init-done
	terraform validate

plan: .terraform/.init-done
	$(call run_with_secrets,plan)

apply: .terraform/.init-done
	$(call run_with_secrets,apply)

destroy: .terraform/.init-done
	$(call run_with_secrets,destroy)

output: .terraform/.init-done
	terraform output -json
