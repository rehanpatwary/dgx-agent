# dgx-agents

A turn-key systemd bundle that runs **OpenClaw** and **Hermes Agent** side-by-side
on an NVIDIA **DGX Spark (GB10)**, both pointed at a local **vLLM** instance via
a **LiteLLM** router that falls back to Anthropic when the local model is down.

```
 OpenClaw ─┐
           ├─►  LiteLLM :4000  ─┬─►  vLLM :8000   (local NVFP4, primary)
 Hermes   ─┘                    └─►  Anthropic    (fallback)
```

## Layout

```
dgx-agents/
├── setup.sh                  # run on the Spark: sudo ./setup.sh
├── uninstall.sh              # sudo ./uninstall.sh [--purge]
├── etc/
│   ├── agents.env.example    # shared secrets template
│   └── litellm.yaml          # router config
├── systemd/
│   ├── vllm.service
│   ├── litellm.service
│   ├── openclaw.service
│   └── hermes.service
├── users/
│   ├── openclaw/openclaw.json
│   └── hermes/hermes.env
└── scripts/
    └── smoke-test.sh
```

## Prerequisites on the Spark

- DGX OS (Ubuntu aarch64) with Docker + the NVIDIA container runtime already
  set up (the stock Spark image ships with this).
- Outbound internet (for the first-time Hugging Face pull + Anthropic fallback).
- A Hugging Face token with access to your chosen NVFP4 model.
- An Anthropic API key (only used when the local model is unhealthy).

## Install

```bash
scp -r dgx-agents user@spark:/tmp/
ssh user@spark
cd /tmp/dgx-agents
sudo ./setup.sh
```

Then edit secrets:

```bash
sudoedit /etc/dgx-agents/agents.env
```

Fill in `HF_TOKEN`, `ANTHROPIC_API_KEY`, and generate a master key:

```bash
openssl rand -hex 32
```

Re-run `sudo ./setup.sh` after changing `LITELLM_MASTER_KEY` so the per-user
configs get re-templated.

## Start

```bash
sudo systemctl enable --now vllm litellm openclaw hermes
sudo journalctl -u vllm -f    # watch the initial weight pull
```

## Smoke test

```bash
sudo ./scripts/smoke-test.sh
```

## Switching models

Edit `/etc/dgx-agents/agents.env`:

```env
VLLM_MODEL=nvidia/Gemma-4-31B-IT-NVFP4
VLLM_TOOL_PARSER=hermes        # or mistral / llama3_json
VLLM_MAX_MODEL_LEN=65536
```

Then:

```bash
sudo systemctl restart vllm
```

Hermes Agent requires ≥ 64K context — don't drop `VLLM_MAX_MODEL_LEN` below
65536 or it will refuse to start.

## Fine-tuning window

Spark's 128 GB unified pool can't hold both vLLM and an Unsloth/QLoRA job
at once. Before kicking off training:

```bash
sudo systemctl stop vllm
# ... run your training job ...
sudo systemctl start vllm
```

LiteLLM will serve Anthropic fallback to both agents in the meantime, so
Hermes cron jobs and OpenClaw heartbeats keep working.

## Two-endpoint variant (optional)

If both agents are heavily active, run a second vLLM on `:8001` with a
smaller model (e.g. Qwen3 8B NVFP4) and add a second `model_name` in
`litellm.yaml`. Point Hermes at the smaller one, OpenClaw at the larger.

## Teardown

```bash
sudo ./uninstall.sh          # keep user data
sudo ./uninstall.sh --purge  # wipe users + HF cache
```
