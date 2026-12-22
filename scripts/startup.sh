#!/usr/bin/env bash
set -euo pipefail

log() {
  printf '[%s] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

: "${TS_AUTHKEY:?TS_AUTHKEY must be set}"
: "${TS_HOSTNAME:=runpod-vllm}"
: "${TS_TAGS:=}"
: "${TAILSCALE_VERSION:=1.106.6}"
: "${MODEL_ID:?MODEL_ID must be set}"
: "${SERVED_MODEL_NAME:?SERVED_MODEL_NAME must be set}"
: "${MAX_MODEL_LEN:?MAX_MODEL_LEN must be set}"
: "${GPU_MEMORY_UTILIZATION:=0.92}"
: "${VLLM_API_KEY:?VLLM_API_KEY must be set}"
: "${VLLM_EXTRA_ARGS:=}"
: "${HF_HOME:=/workspace/hf-cache}"
: "${VLLM_CACHE_ROOT:=/workspace/vllm-cache}"
: "${POD_NAME:=${RUNPOD_POD_ID:-runpod-vllm}}"

export HF_HOME VLLM_CACHE_ROOT

if [[ -z "${HF_TOKEN:-}" ]]; then
  unset HF_TOKEN
fi

TS_DIR="/workspace/tailscale"
TS_BIN_DIR="${TS_DIR}/bin"
TS_VERSION_FILE="${TS_BIN_DIR}/.version"
TS_STATE_FILE="${TS_DIR}/tailscaled.state"
TS_SOCKET="/tmp/tailscaled.sock"
TAILSCALE_BIN="${TS_BIN_DIR}/tailscale"
TAILSCALED_BIN="${TS_BIN_DIR}/tailscaled"

VLLM_PID=""
TAILSCALED_PID=""
SHUTTING_DOWN=0

shutdown() {
  local exit_code="${1:-0}"
  if [[ "${SHUTTING_DOWN}" -eq 1 ]]; then
    return
  fi
  SHUTTING_DOWN=1
  trap '' SIGTERM SIGINT

  if [[ -n "${VLLM_PID}" ]] && kill -0 "${VLLM_PID}" 2>/dev/null; then
    log "Forwarding SIGTERM to vLLM (PID ${VLLM_PID})..."
    kill -TERM "${VLLM_PID}" 2>/dev/null || true
    wait "${VLLM_PID}" 2>/dev/null || true
  fi

  if [[ -S "${TS_SOCKET}" ]] && [[ -x "${TAILSCALE_BIN}" ]]; then
    log "Logging out Tailscale node..."
    "${TAILSCALE_BIN}" --socket="${TS_SOCKET}" logout >/dev/null 2>&1 || true
  fi

  if [[ -n "${TAILSCALED_PID}" ]] && kill -0 "${TAILSCALED_PID}" 2>/dev/null; then
    log "Stopping tailscaled (PID ${TAILSCALED_PID})..."
    kill -TERM "${TAILSCALED_PID}" 2>/dev/null || true
    wait "${TAILSCALED_PID}" 2>/dev/null || true
  fi

  exit "${exit_code}"
}

trap 'shutdown 143' SIGTERM
trap 'shutdown 130' SIGINT
trap 'rc=$?; shutdown "${rc}"' EXIT

mkdir -p "${TS_BIN_DIR}" "${HF_HOME}" "${VLLM_CACHE_ROOT}"

# Cache static Tailscale binaries on /workspace for the pinned version.
INSTALLED_TS_VERSION="$(cat "${TS_VERSION_FILE}" 2>/dev/null || true)"
if [[ ! -x "${TAILSCALE_BIN}" || ! -x "${TAILSCALED_BIN}" || "${INSTALLED_TS_VERSION}" != "${TAILSCALE_VERSION}" ]]; then
  log "Downloading Tailscale ${TAILSCALE_VERSION} static binaries..."
  TS_TMP_DIR="$(mktemp -d)"
  TS_URL="https://pkgs.tailscale.com/stable/tailscale_${TAILSCALE_VERSION}_amd64.tgz"
  curl -fsSL "${TS_URL}" | tar -xzf - -C "${TS_TMP_DIR}" --strip-components=1 \
    "tailscale_${TAILSCALE_VERSION}_amd64/tailscale" \
    "tailscale_${TAILSCALE_VERSION}_amd64/tailscaled"
  chmod +x "${TS_TMP_DIR}/tailscale" "${TS_TMP_DIR}/tailscaled"
  mv -f "${TS_TMP_DIR}/tailscale" "${TAILSCALE_BIN}"
  mv -f "${TS_TMP_DIR}/tailscaled" "${TAILSCALED_BIN}"
  printf '%s' "${TAILSCALE_VERSION}" > "${TS_VERSION_FILE}"
  rm -rf "${TS_TMP_DIR}"
  log "Tailscale ${TAILSCALE_VERSION} installed to ${TS_BIN_DIR}."
else
  log "Using cached Tailscale ${TAILSCALE_VERSION} from ${TS_BIN_DIR}."
fi

log "Starting tailscaled in userspace networking mode..."
"${TAILSCALED_BIN}" \
  --tun=userspace-networking \
  --state="${TS_STATE_FILE}" \
  --socket="${TS_SOCKET}" &
TAILSCALED_PID=$!

SOCKET_READY=0
for _ in $(seq 1 30); do
  if ! kill -0 "${TAILSCALED_PID}" 2>/dev/null; then
    log "ERROR: tailscaled exited unexpectedly while starting."
    exit 1
  fi
  if [[ -S "${TS_SOCKET}" ]]; then
    SOCKET_READY=1
    break
  fi
  sleep 1
done

if [[ "${SOCKET_READY}" -ne 1 ]]; then
  log "ERROR: Timed out waiting for ${TS_SOCKET}."
  exit 1
fi

# Support both OAuth client secrets (tskey-client-*) and standard auth keys (tskey-auth-*).
AUTH_KEY="${TS_AUTHKEY}"
EFFECTIVE_TS_TAGS="${TS_TAGS}"
if [[ "${TS_AUTHKEY}" == tskey-client-* ]]; then
  if [[ "${TS_AUTHKEY}" != *\?* ]]; then
    AUTH_KEY="${TS_AUTHKEY}?ephemeral=true&preauthorized=true"
  fi
  if [[ -z "${EFFECTIVE_TS_TAGS}" ]]; then
    EFFECTIVE_TS_TAGS="tag:runpod"
  fi
fi

TS_UP_ARGS=(
  --socket="${TS_SOCKET}"
  up
  --auth-key="${AUTH_KEY}"
  --hostname="${TS_HOSTNAME}"
  --ssh
  --accept-routes=false
)
if [[ -n "${EFFECTIVE_TS_TAGS}" ]]; then
  TS_UP_ARGS+=(--advertise-tags="${EFFECTIVE_TS_TAGS}")
fi

log "Connecting to tailnet as hostname '${TS_HOSTNAME}'..."
"${TAILSCALE_BIN}" "${TS_UP_ARGS[@]}"

log "Configuring tailscale serve HTTPS proxy to http://127.0.0.1:8000..."
"${TAILSCALE_BIN}" --socket="${TS_SOCKET}" serve --bg http://127.0.0.1:8000

VLLM_ARGS=(
  serve "${MODEL_ID}"
  --host 127.0.0.1
  --port 8000
  --api-key "${VLLM_API_KEY}"
  --served-model-name "${SERVED_MODEL_NAME}"
  --tensor-parallel-size 1
  --max-model-len "${MAX_MODEL_LEN}"
  --gpu-memory-utilization "${GPU_MEMORY_UTILIZATION}"
  --enable-prefix-caching
)
if [[ -n "${VLLM_EXTRA_ARGS}" ]]; then
  read -r -a EXTRA_ARR <<< "${VLLM_EXTRA_ARGS}"
  VLLM_ARGS+=("${EXTRA_ARR[@]}")
fi

log "Starting vLLM for model '${SERVED_MODEL_NAME}' (${MODEL_ID}) with max_model_len=${MAX_MODEL_LEN}..."
vllm "${VLLM_ARGS[@]}" &
VLLM_PID=$!

check_vllm_ready() {
  python3 - <<'PY'
import os
import sys
import urllib.request

req = urllib.request.Request(
    "http://127.0.0.1:8000/v1/models",
    headers={"Authorization": f"Bearer {os.environ['VLLM_API_KEY']}"},
)
try:
    with urllib.request.urlopen(req, timeout=5) as resp:
        sys.exit(0 if 200 <= resp.status < 300 else 1)
except Exception:
    sys.exit(1)
PY
}

log "Waiting for vLLM to become ready on http://127.0.0.1:8000/v1/models (up to 30m)..."
VLLM_READY=0
for attempt in $(seq 1 180); do
  if ! kill -0 "${VLLM_PID}" 2>/dev/null; then
    log "ERROR: vLLM process exited prematurely before becoming ready."
    exit 1
  fi
  if check_vllm_ready; then
    VLLM_READY=1
    log "vLLM is ready (attempt ${attempt}/180)."
    break
  fi
  if [[ "${attempt}" -eq 1 || $((attempt % 3)) -eq 0 ]]; then
    log "Still waiting for vLLM (${attempt}/180)..."
  fi
  sleep 10
done

if [[ "${VLLM_READY}" -ne 1 ]]; then
  log "ERROR: vLLM did not become ready after 180 attempts (30 minutes)."
  exit 1
fi

TS_STATUS_JSON="$("${TAILSCALE_BIN}" --socket="${TS_SOCKET}" status --json 2>/dev/null || true)"
OPENAI_BASE_URL="$(
  printf '%s' "${TS_STATUS_JSON}" | python3 -c '
import json
import sys

raw = sys.stdin.read().strip()
if not raw:
    sys.exit(0)
try:
    data = json.loads(raw)
except Exception:
    sys.exit(0)

self_node = data.get("Self") or {}
dns_name = (self_node.get("DNSName") or "").rstrip(".")
ips = self_node.get("TailscaleIPs") or []
ipv4 = next((ip for ip in ips if "." in ip), ips[0] if ips else "")

if dns_name:
    print(f"https://{dns_name}/v1")
elif ipv4:
    print(f"http://{ipv4}:8000/v1")
' || true
)"

if [[ -n "${OPENAI_BASE_URL}" ]]; then
  log "Private Tailscale OpenAI endpoint: ${OPENAI_BASE_URL}"
else
  log "WARNING: Could not determine Tailscale MagicDNS name or IP from tailscale status."
fi

if [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]]; then
  ENDPOINT_TEXT="${OPENAI_BASE_URL:-unavailable (check tailscale status)}"
  DISPLAY_POD_ID="${RUNPOD_POD_ID:-${POD_NAME}}"
  MESSAGE="$(printf 'RunPod vLLM is ready\nPod: %s (%s)\nOpenAI API (Tailscale): %s\nModel: %s (%s)\nMax Context: %s\nAPI Key: %s\nTailscale SSH: ssh root@%s\n' \
    "${POD_NAME}" \
    "${DISPLAY_POD_ID}" \
    "${ENDPOINT_TEXT}" \
    "${SERVED_MODEL_NAME}" \
    "${MODEL_ID}" \
    "${MAX_MODEL_LEN}" \
    "${VLLM_API_KEY}" \
    "${TS_HOSTNAME}")"

  if printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "${TELEGRAM_BOT_TOKEN}" | \
    curl -fsS --max-time 30 --config - \
      -X POST \
      --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
      --data-urlencode "text=${MESSAGE}" \
      --data-urlencode "disable_web_page_preview=true" \
      >/dev/null; then
    log "Telegram notification sent."
  else
    log "WARNING: Telegram notification failed; continuing to serve vLLM."
  fi
else
  log "Telegram notification skipped: token or chat id not set."
fi

log "Handing over lifecycle tracking to vLLM (PID ${VLLM_PID})."
wait "${VLLM_PID}"
