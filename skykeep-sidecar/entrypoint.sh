#!/usr/bin/env bash
set -euo pipefail

export HOME=/home/ubuntu
export DISPLAY=:99
export DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/dbus-skykeep
export XDG_RUNTIME_DIR=/tmp/xdg-ubuntu
export WEBKIT_DISABLE_COMPOSITING_MODE=1
export WEBKIT_DISABLE_DMABUF_RENDERER=1

mkdir -p "$XDG_RUNTIME_DIR" "$HOME/.local/share/keyrings"
chmod 700 "$XDG_RUNTIME_DIR" "$HOME/.local/share/keyrings"

# 1. Start persistent session D-Bus
rm -f /tmp/dbus-skykeep
dbus-daemon --session --address="$DBUS_SESSION_BUS_ADDRESS" --nofork --nopidfile &
DBUS_PID=$!
for _ in $(seq 1 50); do
  [[ -S /tmp/dbus-skykeep ]] && break
  sleep 0.1
done
if [[ ! -S /tmp/dbus-skykeep ]]; then
  echo "Failed to start D-Bus session daemon" >&2
  exit 1
fi

# 2. Start virtual display (Xvfb) + lightweight window manager
rm -f /tmp/.X99-lock
Xvfb :99 -screen 0 1280x820x24 -nolisten tcp -ac &
XVFB_PID=$!
for _ in $(seq 1 50); do
  if xdpyinfo -display :99 >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done
openbox >/tmp/openbox.log 2>&1 &

# 3. Ensure Secret Service keyring is initialized and unlocked
PASS_FILE="$HOME/.keyring-pass"
if [[ ! -s "$PASS_FILE" ]]; then
  umask 077
  head -c 32 /dev/urandom | base64 | tr -d '\n' > "$PASS_FILE"
  chmod 600 "$PASS_FILE"
fi
export GNOME_KEYRING_CONTROL=""
eval "$(printf '%s' "$(cat "$PASS_FILE")" | gnome-keyring-daemon --daemonize --unlock --components=secrets 2>/tmp/keyring.log || true)"
export GNOME_KEYRING_CONTROL
if [[ ! -f "$HOME/.local/share/keyrings/default" ]]; then
  printf 'login' > "$HOME/.local/share/keyrings/default"
fi
dbus-update-activation-environment --systemd DBUS_SESSION_BUS_ADDRESS DISPLAY XDG_RUNTIME_DIR 2>/dev/null || true

# 4. Optional temporary noVNC server for browser-based Apple SRP + 2FA login
if [[ "${ENABLE_NOVNC:-0}" == "1" ]]; then
  echo "[skykeep-sidecar] Starting temporary noVNC on port 6085..."
  x11vnc -display :99 -forever -shared -nopw -localhost -rfbport 5900 -bg -o /tmp/x11vnc.log
  websockify --web=/usr/share/novnc 6085 localhost:5900 >/tmp/websockify.log 2>&1 &
fi

SKYKEEP_PID=""
cleanup() {
  if [[ -n "$SKYKEEP_PID" ]]; then
    kill "$SKYKEEP_PID" 2>/dev/null || true
    wait "$SKYKEEP_PID" 2>/dev/null || true
  fi
  kill "$XVFB_PID" "$DBUS_PID" 2>/dev/null || true
  exit 0
}
trap cleanup TERM INT

# 5. Keep SkyKeep running so background iCloud sync stays active
while true; do
  echo "[skykeep-sidecar] Launching skykeep --app reminders"
  skykeep --app reminders &
  SKYKEEP_PID=$!
  wait "$SKYKEEP_PID" || echo "[skykeep-sidecar] SkyKeep exited with $?"
  SKYKEEP_PID=""
  sleep 3
done
