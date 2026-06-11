#!/usr/bin/env bash
# ===========================================================================
# claw-heal-watchdog.sh — auto-heal del contenedor claw.
#
# CAUSA RAÍZ (confirmada 2026-05-30) del "se muere ~1 día después de arreglarlo":
# el supervisor interno de OpenClaw hace reinicios **IN-PROCESS** del gateway
# (le manda SIGTERM y lo respawnea, manteniendo vivo el PID 1 del contenedor).
# Tras un reinicio in-process, el harness `claude-cli` **NO se re-registra** →
# TODOS los mensajes de Telegram fallan con
#   "MissingAgentHarnessError: Requested agent harness claude-cli is not registered"
# (el usuario ve "Something went wrong while processing your request").
# Solo lo cura un `docker restart` **COMPLETO**. El bot puede quedar muerto HORAS:
# desde el reinicio in-process hasta que llega un mensaje y recién ahí se loguea
# el error (que es lo único que el watchdog viejo detectaba).
#
# Este watchdog detecta PROACTIVAMENTE el reinicio in-process — el
# `received SIGTERM; shutting down` con el contenedor AÚN corriendo — además de
# `MissingAgentHarnessError` y `Polling stall`, y hace `docker restart` completo.
# Recuperación: de ~horas a <2 min (antes de que el usuario note nada).
#
# systemd --user timer cada 90s. Canónico: repo red-servidores scripts/.
# ===========================================================================
set -uo pipefail
CTR="${CTR:-claw}"
WINDOW="${WINDOW:-3m}"            # ventana de log (docker --since)
COOLDOWN="${COOLDOWN:-300}"      # >WINDOW para no entrar en loop con el propio SIGTERM del restart
STATE="${STATE:-${XDG_RUNTIME_DIR:-/tmp}/claw-heal.last}"
SIGRE='MissingAgentHarnessError|Polling stall detected|received SIGTERM; shutting down'

# Solo actuar si el contenedor está CORRIENDO (no pelear con un `docker stop` manual).
[ "$(docker inspect -f '{{.State.Running}}' "$CTR" 2>/dev/null)" = "true" ] || exit 0

hit="$(docker logs "$CTR" --since "$WINDOW" 2>&1 | grep -aE "$SIGRE" | tail -1)"
[ -n "$hit" ] || exit 0

now="$(date +%s)"; last="$(cat "$STATE" 2>/dev/null || echo 0)"
if [ $((now - last)) -lt "$COOLDOWN" ]; then
  logger -t claw-heal "señal detectada, en cooldown ($((now-last))s): ${hit:0:120}"
  exit 0
fi
echo "$now" > "$STATE"
logger -t claw-heal "AUTO-HEAL: docker restart $CTR por: ${hit:0:160}"
if docker restart "$CTR" >/dev/null 2>&1; then
  command -v notify-send >/dev/null 2>&1 && \
    notify-send -a "Claw" -t 6000 "Claw 🐾" "El gateway se reinició por dentro; lo recuperé (docker restart). Ya responde." 2>/dev/null || true
fi
