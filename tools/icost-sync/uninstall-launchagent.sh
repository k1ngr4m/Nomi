#!/usr/bin/env bash
set -euo pipefail

PLIST_PATH="$HOME/Library/LaunchAgents/com.nomi.icost-sync.plist"
if [[ -f "$PLIST_PATH" ]]; then
  launchctl unload "$PLIST_PATH" >/dev/null 2>&1 || true
  rm -f "$PLIST_PATH"
  echo "[icost-sync] Uninstalled LaunchAgent: $PLIST_PATH"
else
  echo "[icost-sync] LaunchAgent not found."
fi
