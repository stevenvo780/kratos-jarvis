#!/usr/bin/env bash
# loop-liveness.sh — MONITOR EXTERNO (host, independiente de la sesión Claude) del ciclo
# nocturno autónomo + claw. Corre por systemd timer cada 5min. REGISTRA salud a
# loop-liveness.json (claw vivo, restarts, frescura del LOG/loop). Es el "monitor activo" que
# pidió Steven: vive en el host, sobrevive si la sesión Claude muere, y deja rastro.
# READ-ONLY: solo observa y registra (claw-heal.timer ya recupera claw; no duplicamos acción).
set -uo pipefail
OUT=/datos/claw-config/clawd/memory/loop-liveness.json
LOGF=/datos/claw-voice/consigliere-build.md
now=$(date +%s); now_iso=$(date -Is)

H=$(curl -s -m4 http://127.0.0.1:18789/health 2>/dev/null)
claw_ok=false; printf '%s' "$H" | grep -q '"live"' && claw_ok=true
R=$(docker inspect claw --format '{{.RestartCount}}' 2>/dev/null || echo -1)
claw_state=$(docker inspect claw --format '{{.State.Status}}' 2>/dev/null || echo unknown)

# Frescura del loop: usa el marcador de latido (el loop Claude lo toca en cada confirm) o el LOG,
# lo más reciente. El marcador es la señal real de vida (el LOG solo cambia en builds reales;
# en estado estable no se escribe, así que usarlo daría falso LOOP_STALE).
HB=/datos/claw-config/clawd/memory/loop-heartbeat.ts
hb_mtime=$(stat -c %Y "$HB" 2>/dev/null || echo 0)
log_mtime=$(stat -c %Y "$LOGF" 2>/dev/null || echo 0)
fresh=$(( hb_mtime > log_mtime ? hb_mtime : log_mtime ))
age_min=$(( (now - fresh) / 60 ))
loop_stale=false; [ "$age_min" -gt 25 ] && loop_stale=true
last_entry=$(grep -E '^- [0-9]' "$LOGF" 2>/dev/null | tail -1 | cut -c1-80)

# Crons heartbeat de Claude vivos? (no podemos verlos desde el host; inferimos por frescura del loop)
verdict="OK"
[ "$claw_ok" = true ] || verdict="CLAW_DOWN"
[ "$loop_stale" = true ] && verdict="${verdict}+LOOP_STALE"

mkdir -p "$(dirname "$OUT")"
cat > "$OUT" <<JSON
{"ts":"${now_iso}","ts_epoch":${now},"monitor":"loop-liveness.sh (host, externo)",
 "claw_ok":${claw_ok},"claw_state":"${claw_state}","claw_restarts":${R},
 "loop_log_age_min":${age_min},"loop_stale":${loop_stale},
 "loop_last_entry":"$(printf '%s' "$last_entry" | sed 's/"/\\"/g')",
 "verdict":"${verdict}"}
JSON
echo "[loop-liveness] ${verdict} | claw_ok=${claw_ok} restarts=${R} | loop_age=${age_min}m stale=${loop_stale}"
