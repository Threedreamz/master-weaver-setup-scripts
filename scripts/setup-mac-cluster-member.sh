#!/usr/bin/env bash
# setup-mac-cluster-member.sh — one-liner Mac onboarding to Headscale cluster
#
# Usage:
#   export HEADSCALE_AUTH_KEY=hskey-xxxxx
#   curl -fsSL https://setup.threedreamz.org/mac | sh
#
# Or locally:
#   HEADSCALE_AUTH_KEY=hskey-xxxxx bash scripts/setup-mac-cluster-member.sh
#
# Flags via env:
#   HEADSCALE_AUTH_KEY  — required, pre-auth-key from headscale (generated via
#                         scripts/headscale-preauthkey-create.cjs)
#   HEADSCALE_URL       — optional, default https://headscale.threedreamz.org
#   DRY_RUN=1           — show what would happen, don't execute
#   ROLE_OVERRIDE       — optional: inference-server | worker | edge | dev-only
#                         (default = auto-detect from hardware)
#   SKIP_OLLAMA=1       — skip Ollama install + audit (default: install)
#
# Exit codes:
#   0 = success
#   1 = generic error (see message)
#   2 = wrong OS (not macOS)
#   3 = missing required env (HEADSCALE_AUTH_KEY)
#   4 = brew not installed
#   5 = Tailscale.app MAS conflict (uninstall first)

set -euo pipefail

# ---- Colors ----
if [ -t 1 ]; then
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[0;33m'; CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; CYAN=''; BOLD=''; NC=''
fi
ok()    { printf "  ${GREEN}✓${NC} %s\n" "$*"; }
warn()  { printf "  ${YELLOW}!${NC} %s\n" "$*"; }
fail()  { printf "  ${RED}✗${NC} %s\n" "$*" >&2; }
step()  { printf "\n${CYAN}==> ${NC}${BOLD}%s${NC}\n" "$*"; }
dry()   { printf "    ${YELLOW}[DRY-RUN]${NC} would: %s\n" "$*"; }

# ---- Config ----
HEADSCALE_URL="${HEADSCALE_URL:-https://headscale.threedreamz.org}"
DRY_RUN="${DRY_RUN:-0}"
SKIP_OLLAMA="${SKIP_OLLAMA:-0}"
ROLE_OVERRIDE="${ROLE_OVERRIDE:-}"

# ---- Banner ----
printf "${BOLD}Mac Cluster Member Setup${NC}  (mode: "
if [ "$DRY_RUN" = "1" ]; then
  printf "${YELLOW}DRY-RUN${NC}"
else
  printf "${GREEN}LIVE${NC}"
fi
printf ")\n"
printf "Coordinator: %s\n" "$HEADSCALE_URL"

# ---- Pre-flight ----
step "Pre-flight checks"

# 1. macOS only
if [ "$(uname -s)" != "Darwin" ]; then
  fail "This script is macOS-only. Detected: $(uname -s)"
  exit 2
fi
ok "macOS detected: $(sw_vers -productVersion)"

# 2. Required env var
if [ -z "${HEADSCALE_AUTH_KEY:-}" ]; then
  fail "HEADSCALE_AUTH_KEY env var is required"
  printf "\n${YELLOW}Generate one via the orchestrator:${NC}\n"
  printf "    node scripts/headscale-preauthkey-create.cjs --user <your-email> --confirm\n"
  printf "\nThen on this Mac:\n"
  printf "    export HEADSCALE_AUTH_KEY=hskey-xxxxx\n"
  printf "    curl -fsSL https://setup.threedreamz.org/mac | sh\n\n"
  exit 3
fi
KEY_PREVIEW="${HEADSCALE_AUTH_KEY:0:10}…${HEADSCALE_AUTH_KEY: -4}"
ok "HEADSCALE_AUTH_KEY present: $KEY_PREVIEW"

# 3. Homebrew installed
if ! command -v brew >/dev/null 2>&1; then
  fail "Homebrew not installed. Install first: https://brew.sh"
  exit 4
fi
ok "brew installed: $(brew --version | head -1)"

# 4. Tailscale.app MAS-pkg conflict check
if [ -d "/Applications/Tailscale.app" ] && ! [ -x "/opt/homebrew/opt/tailscale/bin/tailscale" ]; then
  fail "Tailscale.app (MAS-version) detected, but brew formula missing."
  printf "    The MAS-version doesn't support --login-server flag.\n"
  printf "    Either uninstall Tailscale.app, OR run: brew install tailscale\n"
  exit 5
fi
ok "no Tailscale.app MAS conflict"

# ---- Hardware Detection ----
step "Hardware detection"

CHIP=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "unknown")
MEMORY_BYTES=$(sysctl -n hw.memsize 2>/dev/null || echo "0")
MEMORY_GB=$((MEMORY_BYTES / 1024 / 1024 / 1024))
HOSTNAME_LOCAL=$(scutil --get LocalHostName 2>/dev/null || hostname -s)
# Use system_profiler for friendly model name (sysctl hw.model returns codes like Mac14,14)
MODEL_NAME=$(system_profiler SPHardwareDataType 2>/dev/null | awk -F': +' '/Model Name/{print $2; exit}')
[ -z "$MODEL_NAME" ] && MODEL_NAME=$(sysctl -n hw.model 2>/dev/null || echo "unknown")
MODEL_ID=$(sysctl -n hw.model 2>/dev/null || echo "unknown")

ok "Chip:     $CHIP"
ok "Memory:   ${MEMORY_GB} GB"
ok "Hostname: $HOSTNAME_LOCAL"
ok "Model:    $MODEL_NAME ($MODEL_ID)"

# ---- Role Detection ----
step "Role detection"

if [ -n "$ROLE_OVERRIDE" ]; then
  ROLE="$ROLE_OVERRIDE"
  ok "Role: $ROLE (manual override)"
else
  case "$MODEL_NAME" in
    Mac*Studio*|Mac*Pro*)
      if [ "$MEMORY_GB" -ge 64 ]; then
        ROLE="inference-server"
      else
        ROLE="worker"
      fi
      ;;
    MacBook*)
      ROLE="worker"
      ;;
    Macmini*)
      ROLE="edge"
      ;;
    *)
      ROLE="dev-only"
      ;;
  esac
  ok "Role: ${BOLD}$ROLE${NC} (auto-detected from $MODEL_NAME + ${MEMORY_GB}GB)"
fi

# ---- Step 1: Tailscale ----
step "Step 1 — Tailscale CLI (brew formula)"

if command -v tailscale >/dev/null 2>&1 && [ -x "/opt/homebrew/opt/tailscale/bin/tailscale" ]; then
  ok "tailscale already installed: $(tailscale version 2>/dev/null | head -1 || echo 'version-unknown')"
else
  if [ "$DRY_RUN" = "1" ]; then
    dry "brew install tailscale"
  else
    brew install tailscale
    ok "tailscale installed"
  fi
fi

# ---- Step 2: tailscaled daemon ----
step "Step 2 — tailscaled launchd service"

if brew services list 2>/dev/null | grep -qE "^tailscale\s+started"; then
  ok "tailscaled already running as service"
else
  if [ "$DRY_RUN" = "1" ]; then
    dry "sudo brew services start tailscale (interactive sudo prompt)"
  else
    printf "  ${YELLOW}!${NC} sudo password required to register tailscaled as system daemon\n"
    sudo brew services start tailscale
    sleep 2
    ok "tailscaled service started"
  fi
fi

# ---- Step 3: Join Headscale ----
step "Step 3 — Join Headscale ($HEADSCALE_URL)"

if [ "$DRY_RUN" = "1" ]; then
  dry "sudo tailscale up --login-server=$HEADSCALE_URL --auth-key=<HEADSCALE_AUTH_KEY> --accept-routes"
else
  CURRENT_IP=$(tailscale ip -4 2>/dev/null | head -1 || echo "")
  if [ -n "$CURRENT_IP" ] && tailscale status 2>/dev/null | grep -qE "^${CURRENT_IP}"; then
    warn "tailscale already up (IP $CURRENT_IP) — forcing re-auth to ensure Headscale binding"
    sudo tailscale logout 2>/dev/null || true
    sleep 1
  fi
  sudo tailscale up \
    --login-server="$HEADSCALE_URL" \
    --auth-key="$HEADSCALE_AUTH_KEY" \
    --accept-routes \
    --timeout=30s
  NEW_IP=$(tailscale ip -4 2>/dev/null | head -1 || echo "?")
  ok "Joined Headscale cluster: tailnet IP = ${BOLD}$NEW_IP${NC}"
fi

# ---- Step 4: Ollama (skippable) ----
if [ "$SKIP_OLLAMA" = "1" ]; then
  step "Step 4 — Ollama (skipped via SKIP_OLLAMA=1)"
else
  step "Step 4 — Ollama LLM runtime"
  if command -v ollama >/dev/null 2>&1; then
    ok "ollama already installed: $(ollama --version 2>/dev/null | head -1 || echo 'unknown')"
  else
    if [ "$DRY_RUN" = "1" ]; then
      dry "brew install ollama"
    else
      brew install ollama
      ok "ollama installed"
    fi
  fi

  # Start daemon if not running
  if pgrep -f "ollama serve" >/dev/null 2>&1; then
    ok "ollama daemon already running"
  elif [ "$DRY_RUN" = "1" ]; then
    dry "brew services start ollama (user-level, no sudo)"
  else
    brew services start ollama 2>/dev/null || ollama serve &
    sleep 2
    ok "ollama daemon started"
  fi
fi

# ---- Step 5: Audit ----
step "Step 5 — Local LLM audit (model inventory)"

if [ "$DRY_RUN" = "1" ]; then
  dry "node scripts/setup-local-llm.cjs --skip-pool (audit only)"
else
  # Find GMW root if running from repo, else skip
  GMW_AUDIT_SCRIPT=""
  for candidate in \
    "$(pwd)/scripts/setup-local-llm.cjs" \
    "$HOME/Documents/Coding/grand-master-weaver/scripts/setup-local-llm.cjs"; do
    if [ -f "$candidate" ]; then
      GMW_AUDIT_SCRIPT="$candidate"
      break
    fi
  done

  if [ -n "$GMW_AUDIT_SCRIPT" ]; then
    node "$GMW_AUDIT_SCRIPT" --skip-pool 2>&1 | tail -20 || warn "audit returned non-zero (informational only)"
  else
    warn "GMW audit script not found locally — skipping model inventory"
    printf "    To audit later: clone grand-master-weaver + run scripts/setup-local-llm.cjs --skip-pool\n"
  fi
fi

# ---- Summary ----
step "Setup complete"

if [ "$DRY_RUN" = "1" ]; then
  printf "  ${YELLOW}DRY-RUN done. Re-run without DRY_RUN=1 to apply.${NC}\n"
else
  TAILNET_IP=$(tailscale ip -4 2>/dev/null | head -1 || echo "?")
  printf "  ${BOLD}Cluster Member Active${NC}\n"
  printf "  Tailnet IP:   %s\n" "$TAILNET_IP"
  printf "  Role:         %s\n" "$ROLE"
  printf "  Coordinator:  %s\n" "$HEADSCALE_URL"
  printf "\n"
  printf "  ${BOLD}Next steps:${NC}\n"
  printf "  1. Pull models if audit showed any missing:\n"
  printf "       ollama pull qwen2.5-coder:14b\n"
  printf "       ollama pull qwen2.5:14b\n"
  printf "       ollama pull llama3.2:3b\n"
  case "$ROLE" in
    inference-server)
      printf "  2. To expose Ollama to LAN/Tailnet for the team:\n"
      printf "       node scripts/setup-mac-studio-mlx-server.cjs --confirm\n"
      printf "       (binds Ollama to 0.0.0.0:11434 via LaunchAgent)\n"
      ;;
    worker)
      printf "  2. Worker-role: Ollama is local-only on :11434 (default).\n"
      printf "     Heartbeat to devtools registers this Mac as available compute.\n"
      ;;
  esac
  printf "  3. Verify cluster membership:\n"
  printf "       tailscale status      # should show 'niklas.threedreamz.com' user\n"
  printf "       tailscale ip -4       # should be 100.64.x.x\n"
fi
