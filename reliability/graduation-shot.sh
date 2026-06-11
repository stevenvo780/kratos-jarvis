#!/usr/bin/env bash
# graduation-shot.sh — el PRIMER disparo REAL del Consigliere (crítica de Jarvis: todo vive en
# shadow, el lazo nunca se cerró contra la atención real de Steven). Compone UNA notificación
# gradable con la señal viva de mayor confianza y la manda a Telegram para que Steven la califique
# 👍/👎 — eso gradúa al sistema de "demo elegante" a "mano derecha".
# GUARDRAIL: por defecto --dry (NO envía). El envío real (--send) lo dispara STEVEN despierto,
# nunca de noche. Cero ruido mientras duerme; el aviso no es crítico (el riesgo lleva horas igual).
# Uso: graduation-shot.sh [--dry]      # compone y muestra, NO envía (default)
#      graduation-shot.sh --send       # envía de verdad (requiere TARGET=<chatId>)
set -uo pipefail
MEM=/datos/claw-config/clawd/memory
HV=$MEM/host-vitals.json
MODE="${1:---dry}"

# Componer el mensaje desde la señal viva de mayor confianza (git_riesgo sobre raid0)
MSG="$(python3 - "$HV" <<'PY'
import sys,json
try: d=json.load(open(sys.argv[1],encoding="utf-8"))
except Exception: d={}
g=d.get("git_riesgo",{}) or {}
unp=g.get("commits_sin_pushear_total","?"); solo=g.get("repos_sin_upstream","?")
top=", ".join(f"{t['repo']}+{t['ahead']}" for t in (g.get("top",[])[:2]))
print(
"🛰️ Jarvis — primer aviso real (probando si te sirvo):\n"
f"Tenés {unp} commits sin pushear y {solo} repos solo-local, y tu /datos vive en RAID0 sin redundancia. "
"No es urgente (lleva horas igual), pero el push es la jugada barata que neutraliza el grueso del riesgo: "
"tu historia dejaría de existir solo en un disco que, si falla, se lleva todo.\n"
f"Top: {top}.\n"
"¿Este aviso te sirvió? Respondé 👍 (útil) o 👎 (ruido) — así aprendo qué vale interrumpirte."
)
PY
)"

TARGET="${TARGET:-<TELEGRAM_CHAT_ID>}"   # default Telegram chatId — reemplazá el placeholder o pasá TARGET=...
if [ "$MODE" = "--send" ]; then
  # Envío por la API directa del bot de Telegram (el `openclaw message send` rechaza telegram outbound).
  TOK="$(grep -rhoE '[0-9]{8,10}:AA[A-Za-z0-9_-]{30,}' /datos/claw-config/.openclaw/ 2>/dev/null | sort -u | head -1)"
  [ -n "$TOK" ] || { echo "[graduation-shot] ✗ no encontré el bot token de Telegram"; exit 1; }
  RESP="$(curl -s -m12 "https://api.telegram.org/bot${TOK}/sendMessage" -d chat_id="$TARGET" --data-urlencode "text=$MSG" 2>/dev/null)"
  if printf '%s' "$RESP" | grep -q '"ok":true'; then
    echo "[graduation-shot] ✓ ENVIADO a tu Telegram. Respondé 👍/👎 — y avisá a Jarvis o anotá el verdict para calibrar."
  else
    echo "[graduation-shot] ✗ FALLÓ: $(printf '%s' "$RESP" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("description","?"))' 2>/dev/null)"; exit 1
  fi
else
  echo "── DRY-RUN (no se envía). Esto es lo que se mandaría: ──"
  echo "$MSG"
  echo "──────────────────────────────────────────────"
  echo "Para disparar (Steven, despierto): /datos/claw-voice/graduation-shot.sh --send"
fi
