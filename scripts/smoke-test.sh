#!/usr/bin/env bash
# smoke-test.sh — verify the stack is healthy end-to-end.
set -euo pipefail

KEY="$(grep ^LITELLM_MASTER_KEY /etc/dgx-agents/agents.env | cut -d= -f2)"
[[ -n "$KEY" ]] || { echo "Could not read LITELLM_MASTER_KEY"; exit 1; }

echo "--- vLLM /v1/models ---"
curl -sf -H "Authorization: Bearer $KEY" http://127.0.0.1:8000/v1/models | head -c 500; echo

echo
echo "--- LiteLLM /health/liveliness ---"
curl -sf http://127.0.0.1:4000/health/liveliness; echo

echo
echo "--- LiteLLM round-trip (primary model) ---"
curl -sf http://127.0.0.1:4000/v1/chat/completions \
  -H "Authorization: Bearer $KEY" \
  -H "Content-Type: application/json" \
  -d '{"model":"primary","messages":[{"role":"user","content":"reply with the word OK"}],"max_tokens":8}' \
  | head -c 500; echo

echo
echo "--- systemd unit states ---"
systemctl is-active vllm litellm openclaw hermes || true
