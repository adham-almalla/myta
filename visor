#!/bin/bash
# Myta's engine. `visor scan`, `visor login`, `visor setup <uuid>`, `visor status`, `visor import [...]`.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
DATA="$HOME/Library/Application Support/VisorMac"
PORT="${VISOR_PORT:-47720}"
BRIDGE="$DIR/bridge/visor-bridge"
# Inside Myta.app the engine sits in jvm/ with its own Java in runtime/; in the project it is the Gradle install.
if [ -x "$DIR/jvm/bin/visor-jvm" ]; then
  JVM="$DIR/jvm/bin/visor-jvm"
else
  JVM="$DIR/desktop/build/install/visor-jvm/bin/visor-jvm"
fi
if [ -x "$DIR/runtime/bin/java" ]; then
  export JAVA_HOME="$DIR/runtime"
else
  export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
fi
# The capture finisher next to this script, wherever this folder lives.
export VISOR_DEVELOP="${VISOR_DEVELOP:-$DIR/develop/visor-develop}"
mkdir -p "$DATA"

cmd="${1:-help}"
case "$cmd" in
  scan) exec "$BRIDGE" scan "${2:-15}" ;;
  login|selftest|help|-h|--help) exec "$JVM" "$@" ;;
  backup)
    [ $# -ge 2 ] || { echo "usage: visor backup <file>"; exit 2; }
    exec "$JVM" backup --to "$2"
    ;;
  restore)
    # The key comes from the backup; the glasses' Bluetooth id is this Mac's own, so find them again.
    [ $# -ge 2 ] || { echo "usage: visor restore <file>"; exit 2; }
    "$JVM" restore --from "$2"
    echo "Looking for your glasses over Bluetooth"
    found="$("$BRIDGE" scan "${3:-25}" 2>/dev/null | awk 'NF { print $1; exit }')"
    if [ -n "$found" ]; then
      echo "$found" > "$DATA/glasses.uuid"
      echo "Found your glasses. Ready to import."
    elif [ -f "$DATA/glasses.uuid" ]; then
      echo "Did not see the glasses now; keeping the ones this Mac already knew."
    else
      echo "error: did not find the glasses. Take them out of the case, unfold them, and restore again."
      exit 1
    fi
    exit 0
    ;;
  setup)
    [ $# -ge 2 ] || { echo "usage: visor setup <uuid from visor scan>"; exit 2; }
    echo "$2" > "$DATA/glasses.uuid"
    set -- setup --glasses "$2" "${@:3}"
    ;;
esac

[ -f "$DATA/glasses.uuid" ] || { echo "No glasses yet: run visor scan, then visor setup <uuid>"; exit 1; }
UUID="$(cat "$DATA/glasses.uuid")"

# The bridge holds the glasses over Bluetooth LE and gives the JVM their L2CAP channel on localhost.
: > "$DATA/bridge.log"
"$BRIDGE" serve "$UUID" "$PORT" 2>> "$DATA/bridge.log" &
BRIDGE_PID=$!
trap 'kill $BRIDGE_PID 2>/dev/null || true' EXIT
echo "Waiting for the glasses over Bluetooth (log: $DATA/bridge.log)"
for _ in $(seq 1 60); do
  grep -q "ready: psm" "$DATA/bridge.log" && break
  kill -0 $BRIDGE_PID 2>/dev/null || { cat "$DATA/bridge.log"; exit 1; }
  sleep 0.5
done
grep -q "ready: psm" "$DATA/bridge.log" || echo "Not reached yet; trying anyway. Take the glasses out of the case."
# macOS gave the glasses a new Bluetooth id: remember it for next time.
moved="$(sed -n 's/^\[bridge\] glasses now at //p' "$DATA/bridge.log" | tail -1)"
if [ -n "$moved" ]; then echo "$moved" > "$DATA/glasses.uuid"; fi

# In the background so a stop (the Mac app's Stop button, Ctrl-C) ends the JVM and the bridge together.
"$JVM" "$@" --port "$PORT" <&0 &
JVM_PID=$!
trap 'kill $JVM_PID $BRIDGE_PID 2>/dev/null || true' EXIT
trap 'exit 143' TERM INT
wait $JVM_PID
