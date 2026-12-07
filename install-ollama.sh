#!/usr/bin/env bash
# Installs Ollama on macOS as a low-priority background launchd service,
# then pulls the models you ask for. Safe to re-run.
#
#   bash install-ollama.sh                      # install, pull qwen3:8b
#   bash install-ollama.sh --background         # same, detached; returns at once
#   MODELS="qwen3:4b qwen3:8b" bash install-ollama.sh
#   WEBHOOK_URL=https://... bash install-ollama.sh --background
#   bash install-ollama.sh --uninstall          # remove the service (keeps models)
#
# Optional environment variables (defaults shown):
#   MODELS=qwen3:8b          space-separated models to pull
#   NUM_PARALLEL=1           requests handled at once
#   MAX_LOADED_MODELS=1      models held in memory at once
#   KEEP_ALIVE=2m            how long a model stays in memory when idle
#   NICE=10                  CPU priority (higher = yields more to the user)
#   WEBHOOK_URL=             if set, a JSON status is POSTed here when the
#                            install finishes or fails
#
# The server listens on localhost only. This script never changes that.

set -euo pipefail

LABEL="com.local.ollama"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/ollama.log"
INSTALL_LOG="$HOME/Library/Logs/ollama-install.log"
DOMAIN="gui/$(id -u)"

MODELS="${MODELS:-qwen3:8b}"
NUM_PARALLEL="${NUM_PARALLEL:-1}"
MAX_LOADED_MODELS="${MAX_LOADED_MODELS:-1}"
KEEP_ALIVE="${KEEP_ALIVE:-2m}"
NICE="${NICE:-10}"
WEBHOOK_URL="${WEBHOOK_URL:-}"

say() { printf '==> %s\n' "$*"; }

# Put an already-installed Homebrew on PATH (it is not there in fresh shells
# or launchd jobs on Apple silicon). Returns 1 if Homebrew is not installed.
load_brew() {
  command -v brew >/dev/null 2>&1 && return 0
  local b
  for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$b" ]; then eval "$("$b" shellenv)"; return 0; fi
  done
  return 1
}

# Skip if Homebrew is present; otherwise install it with the official
# installer. This runs in the foreground (before any detaching) because the
# installer needs your admin password. Needs an administrator account.
ensure_brew() {
  if load_brew; then say "Homebrew already installed, skipping"; return 0; fi
  say "Homebrew not found. Installing it (you may be asked for your password)."
  if [ -t 0 ]; then sudo -v || { echo "error: administrator access is required to install Homebrew" >&2; exit 1; }; fi
  # Keep the sudo ticket alive while the installer runs (it can take minutes).
  ( while kill -0 "$$" 2>/dev/null; do sudo -n true 2>/dev/null; sleep 50; done ) &
  local keepalive=$!
  NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
    || { kill "$keepalive" 2>/dev/null || true; echo "error: Homebrew install failed" >&2; exit 1; }
  kill "$keepalive" 2>/dev/null || true
  load_brew || { echo "error: Homebrew installed but not found; open a new Terminal and re-run" >&2; exit 1; }
  say "Homebrew installed"
}

BACKGROUND=0
UNINSTALL=0
for arg in "$@"; do
  case "$arg" in
    --background) BACKGROUND=1 ;;
    --uninstall)  UNINSTALL=1 ;;
    *) printf 'error: unknown option %s\n' "$arg" >&2; exit 2 ;;
  esac
done

[ "$(uname -s)" = "Darwin" ] || { echo "error: this script is for macOS only" >&2; exit 1; }

if [ "$UNINSTALL" = 1 ]; then
  say "Stopping and removing $LABEL"
  launchctl bootout "$DOMAIN" "$PLIST" 2>/dev/null || true
  rm -f "$PLIST"
  say "Done. Models in ~/.ollama were left in place."
  exit 0
fi

# Homebrew first, in the foreground, so a password prompt can be answered.
ensure_brew

# Detach: re-run this script in the background, kept awake with caffeinate,
# and return immediately. Progress goes to $INSTALL_LOG.
if [ "$BACKGROUND" = 1 ]; then
  case "$0" in
    /*|./*|../*|*/*) SELF="$0" ;;
    *) SELF="$(pwd)/$0" ;;
  esac
  [ -f "$SELF" ] || { echo "error: --background needs the script saved as a file (not piped)" >&2; exit 1; }
  mkdir -p "$HOME/Library/Logs"
  if command -v caffeinate >/dev/null 2>&1; then
    nohup caffeinate -i bash "$SELF" >"$INSTALL_LOG" 2>&1 &
  else
    nohup bash "$SELF" >"$INSTALL_LOG" 2>&1 &
  fi
  disown 2>/dev/null || true
  say "Installing in the background (pid $!). Follow progress with:"
  say "  tail -f $INSTALL_LOG"
  exit 0
fi

# ---- status reporting -------------------------------------------------------
STATUS="failed"
STEP="starting"
ERR_MSG=""
START_TS="$(date +%s)"

json_escape() { printf '%s' "$1" | tr -d '\r' | tr '\n' ' ' | sed 's/\\/\\\\/g; s/"/\\"/g'; }

post_status() {
  [ -n "$WEBHOOK_URL" ] || return 0
  local elapsed=$(( $(date +%s) - START_TS ))
  local host body text
  host="$(hostname -s)"
  case "$WEBHOOK_URL" in
    https://discord.com/api/webhooks/*|https://discordapp.com/api/webhooks/*)
      # Discord needs a "content" field; a plain status object is rejected.
      if [ "$STATUS" = "success" ]; then
        text="[OK] Ollama installed on $host in ${elapsed}s. Models: $MODELS"
      else
        text="[FAILED] Ollama install on $host stopped at: $STEP. $ERR_MSG"
      fi
      body=$(printf '{"content":"%s"}' "$(json_escape "$text")")
      ;;
    *)
      body=$(printf '{"status":"%s","step":"%s","error":"%s","host":"%s","models":"%s","seconds":%s}' \
        "$STATUS" "$(json_escape "$STEP")" "$(json_escape "$ERR_MSG")" \
        "$(json_escape "$host")" "$(json_escape "$MODELS")" "$elapsed")
      ;;
  esac
  curl -fsS -m 15 -X POST -H 'Content-Type: application/json' -d "$body" "$WEBHOOK_URL" >/dev/null 2>&1 \
    && say "Status posted to webhook" \
    || say "warning: could not post status to webhook"
}
trap post_status EXIT

die() { ERR_MSG="$*"; printf 'error: %s\n' "$*" >&2; exit 1; }
# -----------------------------------------------------------------------------

[ "$(uname -m)" = "arm64" ] || say "warning: not Apple silicon; models will run on the CPU and be slow"

STEP="checking Homebrew"
load_brew || die "Homebrew not found. Re-run this script to install it, or install it from https://brew.sh."

if [ -d "/Applications/Ollama.app" ]; then
  say "warning: Ollama.app is installed. Quit it and remove it from Login Items, or it will fight this service for port 11434."
fi

STEP="installing Ollama"
say "Installing Ollama with Homebrew"
brew list ollama >/dev/null 2>&1 || brew install ollama
brew services stop ollama >/dev/null 2>&1 || true

OLLAMA_BIN="$(brew --prefix)/bin/ollama"
[ -x "$OLLAMA_BIN" ] || die "ollama binary not found at $OLLAMA_BIN"

STEP="writing launchd service"
say "Writing $PLIST"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$OLLAMA_BIN</string>
    <string>serve</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>OLLAMA_NUM_PARALLEL</key><string>$NUM_PARALLEL</string>
    <key>OLLAMA_MAX_LOADED_MODELS</key><string>$MAX_LOADED_MODELS</string>
    <key>OLLAMA_KEEP_ALIVE</key><string>$KEEP_ALIVE</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>Nice</key><integer>$NICE</integer>
  <key>LowPriorityIO</key><true/>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
plutil -lint "$PLIST" >/dev/null || die "generated plist is invalid"

STEP="starting service"
say "Starting service"
launchctl bootout "$DOMAIN" "$PLIST" 2>/dev/null || true
launchctl bootstrap "$DOMAIN" "$PLIST"

STEP="waiting for server"
say "Waiting for the server"
for _ in $(seq 1 30); do
  curl -fsS http://localhost:11434/api/tags >/dev/null 2>&1 && break
  sleep 1
done
curl -fsS http://localhost:11434/api/tags >/dev/null 2>&1 || die "server did not come up; see $LOG"

for m in $MODELS; do
  STEP="pulling model $m"
  say "Pulling $m"
  "$OLLAMA_BIN" pull "$m" || die "failed to pull $m"
done

STATUS="success"
STEP="done"
say "Ready: http://localhost:11434 (localhost only). Logs: $LOG"
say "Remove with: bash $0 --uninstall"
