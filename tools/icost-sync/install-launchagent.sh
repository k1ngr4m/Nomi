#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
NODE_BIN="$(command -v node)"
CONFIG_DIR="$HOME/.config/nomi"
CONFIG_FILE="$CONFIG_DIR/icost-sync.json"
PLIST_PATH="$HOME/Library/LaunchAgents/com.nomi.icost-sync.plist"
LOG_DIR="$HOME/Library/Logs/nomi-icost-sync"

SERVER_URL="${1:-${NOMI_SERVER_URL:-}}"
SYNC_TOKEN="${2:-${NOMI_SYNC_TOKEN:-}}"

if [[ -z "$SERVER_URL" || -z "$SYNC_TOKEN" ]]; then
  echo "Usage: ./install-launchagent.sh <NOMI_SERVER_URL> <NOMI_SYNC_TOKEN>"
  echo "Example: ./install-launchagent.sh http://49.235.23.27:28471 nomi_sc_xxxx"
  exit 1
fi

if [[ ! -d "$SCRIPT_DIR/node_modules/realm" ]]; then
  echo "[icost-sync] Installing npm dependencies..."
  (cd "$SCRIPT_DIR" && npm install --no-audit --no-fund)
fi

if [[ ! -f "$SCRIPT_DIR/node_modules/realm/prebuilds/node/realm.node" ]]; then
  echo "[icost-sync] Fetching Realm N-API prebuild for macOS..."
  (cd "$SCRIPT_DIR/node_modules/realm" && npx prebuild-install --runtime napi --target 6)
fi

mkdir -p "$CONFIG_DIR" "$LOG_DIR" "$HOME/Library/LaunchAgents"
cat > "$CONFIG_FILE" <<EOF
{
  "serverUrl": "${SERVER_URL%/}",
  "syncToken": "$SYNC_TOKEN",
  "intervalSeconds": 1800
}
EOF
chmod 600 "$CONFIG_FILE"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.nomi.icost-sync</string>
  <key>ProgramArguments</key>
  <array>
    <string>$NODE_BIN</string>
    <string>$SCRIPT_DIR/src/syncer.js</string>
    <string>--daemon</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$LOG_DIR/stdout.log</string>
  <key>StandardErrorPath</key>
  <string>$LOG_DIR/stderr.log</string>
</dict>
</plist>
EOF

launchctl unload "$PLIST_PATH" >/dev/null 2>&1 || true
launchctl load "$PLIST_PATH"

echo "[icost-sync] Installed & started LaunchAgent: $PLIST_PATH"
echo "[icost-sync] Logs: $LOG_DIR/stdout.log"
