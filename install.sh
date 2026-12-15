#!/usr/bin/env bash
# Install all three Command Code pieces for omp:
#   1. the local commandcode-proxy (git clone + launchd service on macOS)
#   2. the command-code provider/login extension
#   3. the commandcode-usage extension
# Both extensions ship as one omp plugin (this repo).
set -euo pipefail

PROXY_REPO="${COMMANDCODE_PROXY_REPO:-https://github.com/keethesh/commandcode-proxy.git}"
PLUGIN_REPO="${COMMANDCODE_OMP_REPO:-github:keethesh/commandcode-omp}"
PROXY_DIR="${COMMANDCODE_PROXY_DIR:-$HOME/commandcode-proxy}"

fail() { echo "error: $*" >&2; exit 1; }
command -v git >/dev/null 2>&1 || fail "git is required"
command -v bun >/dev/null 2>&1 || fail "bun is required (https://bun.sh)"
command -v omp >/dev/null 2>&1 || fail "omp is required (https://omp.sh)"
command -v curl >/dev/null 2>&1 || fail "curl is required"

echo "==> 1/3 commandcode-proxy"
if [ ! -d "$PROXY_DIR/.git" ]; then
  mkdir -p "$(dirname "$PROXY_DIR")"
  git clone --depth 1 "$PROXY_REPO" "$PROXY_DIR"
else
  echo "    already present at $PROXY_DIR"
fi

PORT="$(cd "$PROXY_DIR" && bun -e 'const c = await Bun.file("config.json").json().catch(() => ({})); console.log(Number(c.port) || 3050)')"
BUN_BIN="$(command -v bun)"

if [ "$(uname -s)" = "Darwin" ]; then
  PLIST="$HOME/Library/LaunchAgents/com.commandcode.proxy.plist"
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.commandcode.proxy</string>
    <key>ProgramArguments</key>
    <array>
        <string>${BUN_BIN}</string>
        <string>${PROXY_DIR}/proxy.mjs</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>CC_STREAM_IDLE_MS</key>
        <string>180000</string>
        <key>CC_NONSTREAM_IDLE_MS</key>
        <string>300000</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${PROXY_DIR}/proxy.log</string>
    <key>StandardErrorPath</key>
    <string>${PROXY_DIR}/proxy.err.log</string>
</dict>
</plist>
EOF
  UID_NUM="$(id -u)"
  launchctl bootout "gui/${UID_NUM}/com.commandcode.proxy" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/${UID_NUM}" "$PLIST" >/dev/null 2>&1 || true
  launchctl kickstart -k "gui/${UID_NUM}/com.commandcode.proxy" >/dev/null 2>&1 || true
else
  echo "    non-macOS: start manually with: (cd \"$PROXY_DIR\" && bun proxy.mjs)"
fi

for _ in $(seq 1 30); do
  if curl -fsS -m 1 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
    echo "    proxy healthy on 127.0.0.1:${PORT}"
    break
  fi
  sleep 0.5
done
curl -fsS -m 2 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1 || fail "proxy did not become healthy on port ${PORT}"

echo "==> 2/3 omp plugin (provider + usage extensions)"
SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/package.json" ] && [ -d "$SCRIPT_DIR/extensions" ]; then
  omp plugin link "$SCRIPT_DIR"
else
  omp plugin install "$PLUGIN_REPO"
fi

# Migrate the old loose files/config entries so extensions are not registered twice.
AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.omp/agent}"
CONFIG="$AGENT_DIR/config.yml"
if [ -f "$CONFIG" ] && grep -qE '^[[:space:]]+-[[:space:]]+.*/(command-code|commandcode-usage)\.ts[[:space:]]*$' "$CONFIG"; then
  cp "$CONFIG" "$CONFIG.bak-commandcode"
  TMP="$(mktemp)"
  awk '
    /^extensions:[[:space:]]*$/ { in_ext=1; buf=$0 "\n"; kept=0; next }
    in_ext && /^[[:space:]]+-[[:space:]]/ {
      if ($0 ~ /(command-code|commandcode-usage)\.ts[[:space:]]*$/) next
      buf = buf $0 "\n"; kept=1; next
    }
    in_ext { in_ext=0; if (kept) printf "%s", buf }
    { print }
    END { if (in_ext && kept) printf "%s", buf }
  ' "$CONFIG" > "$TMP"
  mv "$TMP" "$CONFIG"
fi
if [ -f "$AGENT_DIR/extensions/command-code.ts" ]; then
  mv "$AGENT_DIR/extensions/command-code.ts" "$AGENT_DIR/extensions/command-code.ts.bak-commandcode"
fi
if [ -f "$HOME/.omp/extensions/commandcode-usage.ts" ]; then
  mv "$HOME/.omp/extensions/commandcode-usage.ts" "$HOME/.omp/extensions/commandcode-usage.ts.bak-commandcode"
fi

# models.yml is what makes omp discover the provider's models (the extension only
# supplies login/baseUrl at runtime). Add the provider block when missing.
MODELS_YML="$AGENT_DIR/models.yml"
MODELS_BLOCK="  command-code:
    baseUrl: http://127.0.0.1:${PORT}/v1
    api: openai-completions
    auth: oauth
    discovery:
      type: openai-models-list"
if [ ! -f "$MODELS_YML" ]; then
  mkdir -p "$(dirname "$MODELS_YML")"
  printf 'providers:\n%s\n' "$MODELS_BLOCK" > "$MODELS_YML"
elif ! grep -qE '^[[:space:]]{2}command-code:[[:space:]]*$' "$MODELS_YML"; then
  if grep -qE '^providers:[[:space:]]*$' "$MODELS_YML"; then
    BLOCK="$MODELS_BLOCK" awk '{ print; if ($0 ~ /^providers:[[:space:]]*$/ && !done) { print ENVIRON["BLOCK"]; done=1 } }' "$MODELS_YML" > "$MODELS_YML.tmp"
    mv "$MODELS_YML.tmp" "$MODELS_YML"
  else
    printf '\nproviders:\n%s\n' "$MODELS_BLOCK" >> "$MODELS_YML"
  fi
fi

echo "==> 3/3 done"
echo "Restart omp, then: /login command-code (one key per account) and omp models refresh"
