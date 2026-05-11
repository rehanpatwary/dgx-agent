#!/usr/bin/env bash
# setup.sh — install the dgx-agents bundle on a fresh DGX Spark.
# Run as root:  sudo ./setup.sh
set -euo pipefail

BUNDLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ETC_SRC="$BUNDLE_DIR/etc"
UNIT_SRC="$BUNDLE_DIR/systemd"
USER_SRC="$BUNDLE_DIR/users"

log()  { printf '\033[1;36m[setup]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m  %s\n' "$*"; }
die()  { printf '\033[1;31m[fail]\033[0m  %s\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run as root (sudo ./setup.sh)."

# ---------- 1. Preflight ----------
log "Checking prerequisites..."
command -v docker >/dev/null || die "Docker is not installed."
docker info >/dev/null 2>&1 || die "Docker daemon not reachable."
command -v curl >/dev/null  || die "curl is required."
command -v npm  >/dev/null  || warn "npm not found — will attempt to install Node.js 22."
command -v python3 >/dev/null || die "python3 is required."

# NVIDIA container runtime check
if ! docker info 2>/dev/null | grep -qi nvidia; then
  warn "nvidia runtime not detected in docker info. GPU access may fail."
fi

# ---------- 2. /etc/dgx-agents ----------
log "Installing /etc/dgx-agents/..."
install -d -o root -g root -m 0750 /etc/dgx-agents
install -o root -g root -m 0644 "$ETC_SRC/litellm.yaml" /etc/dgx-agents/litellm.yaml

if [[ ! -f /etc/dgx-agents/agents.env ]]; then
  install -o root -g root -m 0600 "$ETC_SRC/agents.env.example" /etc/dgx-agents/agents.env
  warn "Created /etc/dgx-agents/agents.env from template. EDIT IT before starting services."
else
  log "/etc/dgx-agents/agents.env already exists — leaving it alone."
fi

install -d -o root -g root -m 0755 /var/cache/huggingface

# ---------- 3. Agent users ----------
log "Creating agent users (openclaw, hermes)..."
for u in openclaw hermes; do
  if ! id "$u" >/dev/null 2>&1; then
    useradd -m -s /bin/bash "$u"
    log "  created user: $u"
  else
    log "  user $u already exists"
  fi
done

# ---------- 4. Install OpenClaw ----------
log "Installing OpenClaw (global npm package)..."
if ! command -v npm >/dev/null; then
  log "  installing Node.js 22 via NodeSource..."
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
  apt-get install -y nodejs
fi
npm install -g openclaw >/dev/null
OPENCLAW_BIN="$(command -v openclaw)"
log "  openclaw at: $OPENCLAW_BIN"

# ---------- 5. Install Hermes Agent ----------
log "Installing Hermes Agent (as user hermes)..."
sudo -u hermes -H bash -c '
  set -e
  if [[ ! -x "$HOME/.local/bin/hermes" ]]; then
    curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash
  else
    echo "  hermes already installed"
  fi
'

# ---------- 6. Drop in per-user config files ----------
log "Installing per-user configs..."

# Pull master key so we can substitute into configs. Source in a subshell
# to avoid leaking into this script's environment.
LITELLM_KEY="$(bash -c 'set -a; . /etc/dgx-agents/agents.env; set +a; printf %s "$LITELLM_MASTER_KEY"')"
if [[ -z "$LITELLM_KEY" || "$LITELLM_KEY" == "sk-local-replace-with-random-hex" ]]; then
  warn "LITELLM_MASTER_KEY is unset or still the default."
  warn "Generate one with:  openssl rand -hex 32"
  warn "Then edit /etc/dgx-agents/agents.env and re-run this script."
fi

# OpenClaw
install -d -o openclaw -g openclaw -m 0700 /home/openclaw/.openclaw
install -d -o openclaw -g openclaw -m 0700 /home/openclaw/.openclaw/workspace
sed "s|__LITELLM_MASTER_KEY__|${LITELLM_KEY}|g" \
  "$USER_SRC/openclaw/openclaw.json" \
  > /home/openclaw/.openclaw/openclaw.json
chown openclaw:openclaw /home/openclaw/.openclaw/openclaw.json
chmod 0600 /home/openclaw/.openclaw/openclaw.json

# Hermes
install -d -o hermes -g hermes -m 0700 /home/hermes/.hermes
sed "s|__LITELLM_MASTER_KEY__|${LITELLM_KEY}|g" \
  "$USER_SRC/hermes/hermes.env" \
  > /home/hermes/.hermes/.env
chown hermes:hermes /home/hermes/.hermes/.env
chmod 0600 /home/hermes/.hermes/.env

# ---------- 7. systemd units ----------
log "Installing systemd units..."
for unit in vllm litellm openclaw hermes; do
  install -o root -g root -m 0644 "$UNIT_SRC/${unit}.service" "/etc/systemd/system/${unit}.service"
done
systemctl daemon-reload

# ---------- 8. Done ----------
cat <<'EOF'

----------------------------------------------------------------
  Install complete.

  Next steps:

  1. Edit secrets:
       sudoedit /etc/dgx-agents/agents.env
     Fill in HF_TOKEN, ANTHROPIC_API_KEY, LITELLM_MASTER_KEY.
     If you changed the master key, re-run this script so
     per-user configs get re-templated.

  2. (Optional) pick a different model — edit VLLM_MODEL in
     /etc/dgx-agents/agents.env.

  3. Start everything:
       sudo systemctl enable --now vllm litellm openclaw hermes

  4. Watch the logs:
       sudo journalctl -u vllm     -f
       sudo journalctl -u litellm  -f
       sudo journalctl -u openclaw -f
       sudo journalctl -u hermes   -f

  5. Smoke test the router:
       curl http://127.0.0.1:4000/v1/chat/completions \
         -H "Authorization: Bearer $(sudo grep LITELLM_MASTER_KEY \
              /etc/dgx-agents/agents.env | cut -d= -f2)" \
         -H "Content-Type: application/json" \
         -d '{"model":"primary","messages":[{"role":"user","content":"hi"}]}'

  To tear down:  sudo ./uninstall.sh
----------------------------------------------------------------
EOF
