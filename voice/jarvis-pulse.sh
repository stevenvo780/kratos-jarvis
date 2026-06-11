#!/usr/bin/env bash
# jarvis-pulse.sh — Pulso matutino unificado de Jarvis: integra todo el suite
# (claw + estabilidad + vitales + workspaces) en UN mensaje conciso para Telegram/voz.
# Read-only. Uso: jarvis-pulse.sh
set -uo pipefail
VD=/datos/claw-config/.openclaw/vitals
echo "🌅 *Pulso Jarvis* — $(date '+%A %d/%m %Y, %H:%M')"

# --- claw ---
h=$(curl -s -m4 http://127.0.0.1:18789/health 2>/dev/null)
rc=$(docker inspect claw --format '{{.RestartCount}}' 2>/dev/null || echo "?")
if echo "$h" | grep -q '"ok":true'; then
  echo "🤖 claw: 🟢 vivo y respondiendo (restarts docker: ${rc})"
else
  echo "🤖 claw: 🔴 NO responde — revisá la torre"
fi

# --- estabilidad (condensado) ---
echo "📊 Estabilidad (8h):"
/datos/claw-voice/claw-stability-digest.sh 8 2>/dev/null | grep -E "Errores:|Turnos|Veredicto" | sed 's/^/   /'

# --- vitales ---
echo "🩺 Vitales:"
if [ -f "$VD/latest.json" ]; then
  python3 "$VD/jarvis-vitals.py" "$VD/latest.json" 2>/dev/null | grep -vE "^_|consejo médico" | sed 's/^/   /' | head -12
else
  echo "   (sin fuente conectada — elegí wearable/Google Fit en $VD/SCHEMA.md)"
fi

# --- workspaces ---
ws=$(timeout 25 du -sh /datos/workspaces 2>/dev/null | cut -f1)
echo "🧹 Workspaces: ${ws:-?} ocupado · corré workspace-hygiene.sh para ver basura recuperable"

# --- fleet ---
echo "🛰️ Fleet Sentinel activo (te avisa solo si un host falla)."
