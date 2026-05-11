#!/usr/bin/env bash
# uninstall.sh — stop services and remove the dgx-agents bundle.
# Preserves user data under /home/openclaw and /home/hermes unless --purge.
set -euo pipefail

PURGE=0
[[ "${1-}" == "--purge" ]] && PURGE=1

log()  { printf '\033[1;36m[uninstall]\033[0m %s\n' "$*"; }

[[ $EUID -eq 0 ]] || { echo "Run as root"; exit 1; }

log "Stopping services..."
for u in hermes openclaw litellm vllm; do
  systemctl disable --now "$u" 2>/dev/null || true
done

log "Removing unit files..."
for u in vllm litellm openclaw hermes; do
  rm -f "/etc/systemd/system/${u}.service"
done
systemctl daemon-reload

log "Removing /etc/dgx-agents..."
rm -rf /etc/dgx-agents

if [[ $PURGE -eq 1 ]]; then
  log "--purge: removing agent users and their home directories..."
  for u in openclaw hermes; do
    id "$u" >/dev/null 2>&1 && userdel -r "$u" 2>/dev/null || true
  done
  log "--purge: removing Hugging Face cache..."
  rm -rf /var/cache/huggingface
else
  log "Leaving /home/openclaw, /home/hermes, and /var/cache/huggingface in place."
  log "Pass --purge to remove them too."
fi

log "Done."
