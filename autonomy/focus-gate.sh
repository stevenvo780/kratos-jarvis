#!/usr/bin/env bash
# focus-gate.sh — Órgano 3 (gate) del Consigliere, en MODO SHADOW.
# Dada una notificación entrante + el estado de atención de Steven (attention-state.json
# que escribe focus-guard-state.sh), DECIDE si vale interrumpir AHORA y registra la
# decisión en un ledger shadow. NO borra, NO suprime, NO envía: solo recomienda y loguea,
# para validar la política ANTES de darle manos. Filosofía: "cada notificación debe tener valor".
#
# Uso:
#   focus-gate.sh --type <tipo> --text "..." [--source <x>] [--prio low|normal|high|critical]
#   echo '{"type":"...","text":"...","source":"...","prio":"..."}' | focus-gate.sh
# Decisiones: PASA (interrumpir ya) | DIFIERE (encolar hasta salir de flow) | AGRUPA (al digest).
set -uo pipefail
STATE="${ATTN_STATE:-/datos/claw-config/clawd/memory/attention-state.json}"
LEDGER="${FOCUS_LEDGER:-/datos/claw-config/clawd/memory/focus-gate-shadow.jsonl}"
STALE_S=1800   # >30min sin refresco del sensor => estado UNKNOWN (conservador)

TYPE="" ; TEXT="" ; SOURCE="" ; PRIO="normal"
while [ $# -gt 0 ]; do
  case "$1" in
    --type) TYPE="$2"; shift 2;;
    --text) TEXT="$2"; shift 2;;
    --source) SOURCE="$2"; shift 2;;
    --prio) PRIO="$2"; shift 2;;
    *) shift;;
  esac
done
# stdin JSON (si no vinieron flags)
if [ -z "$TEXT" ] && [ ! -t 0 ]; then
  IN="$(cat)"
  if [ -n "$IN" ]; then
    eval "$(printf '%s' "$IN" | python3 -c "
import sys,json,shlex
d=json.load(sys.stdin)
for k,v in (('TYPE','type'),('TEXT','text'),('SOURCE','source'),('PRIO','prio')):
    val=str(d.get(v,'') or '')
    if val: print(f'{k}={shlex.quote(val)}')
")"
  fi
fi
[ -n "$TEXT$TYPE" ] || { echo "uso: focus-gate.sh --type T --text '...' [--source S] [--prio P]" >&2; exit 2; }

now=$(date +%s); now_iso=$(date -Is)
# --- Estado de atención (con chequeo de frescura) ---
estado="UNKNOWN"; ev="sin attention-state"; age=-1
if [ -f "$STATE" ]; then
  estado=$(python3 -c "import json;print(json.load(open('$STATE')).get('estado','UNKNOWN'))" 2>/dev/null || echo UNKNOWN)
  st_epoch=$(python3 -c "import json;print(json.load(open('$STATE')).get('ts_epoch',0))" 2>/dev/null || echo 0)
  ev=$(python3 -c "import json;print(json.load(open('$STATE')).get('evidencia',''))" 2>/dev/null || echo "")
  age=$((now - ${st_epoch:-0}))
  if [ "$age" -gt "$STALE_S" ] || [ "${st_epoch:-0}" -eq 0 ]; then estado="UNKNOWN"; ev="sensor stale (${age}s)"; fi
fi

# --- Clasificación de urgencia (rule-based, sesgo conservador a NO interrumpir flow) ---
blob="$(printf '%s\n%s\n%s\n%s' "$PRIO" "$TYPE" "$SOURCE" "$TEXT" | tr '[:upper:]' '[:lower:]')"
urg="VALIOSA"; razon=""
# Principio (Jarvis): PASA-en-FLOW se gana por irreversible-Y-accionable-ahora, no por "grave".
# CRITICA = rompe FLOW (raid/disco/seguridad-en-curso/deadline-ya/ping explícito).
# ALTA = importante pero diferible (se comporta como VALIOSA: difiere en FLOW, pasa en hueco).
if printf '%s' "$blob" | grep -Eq 'critical|raid degrad|raid0 sin|degradad|disco caíd|disk fail|md[0-9].*degrad|doomsday|caíd|caid|down|offline|no responde|security|seguridad|brecha|breach|vault|filtrad|deadman|dead-man|urgente|emergenc|ahora mismo|deadline hoy|vence hoy|se cayó|se cayo'; then
  urg="CRITICA"; razon="patrón crítico irreversible+accionable-ahora (rompe FLOW)"
# RUIDO: heartbeats/digests/status rutinario/confirmaciones triviales
elif printf '%s' "$blob" | grep -Eq 'heartbeat|keepalive|digest|status ok|sigo (vivo|trabajando)|healthy|ping ok|rutina|cron ok|backup ok|sin novedad|all good|todo ok|nada nuevo'; then
  urg="RUIDO"; razon="status rutinario / sin info nueva"
else
  # prio: critical→CRITICA; high→ALTA (importante pero diferible, NO rompe FLOW); low→RUIDO
  case "$PRIO" in
    low) urg="RUIDO"; razon="prio=low";;
    critical) urg="CRITICA"; razon="prio=critical";;
    high) urg="ALTA"; razon="prio=high (importante pero diferible)";;
    *) urg="VALIOSA"; razon="accionable/nuevo (default)";;
  esac
fi

# --- Matriz de decisión (estado de atención × urgencia) ---
accion="DIFIERE"
case "$estado:$urg" in
  *:CRITICA)                  accion="PASA";   why="crítico irreversible+accionable: interrumpe en cualquier estado";;
  FLOW:ALTA|FLOW:VALIOSA)     accion="DIFIERE";why="en FLOW solo rompe lo crítico; importante/valioso espera al hueco";;
  FLOW:RUIDO)                 accion="AGRUPA"; why="ruido en FLOW → al digest";;
  ACTIVO:ALTA|ACTIVO:VALIOSA) accion="PASA";   why="activo (no deep-flow): importante/valioso vale interrumpir";;
  ACTIVO:RUIDO)               accion="AGRUPA"; why="ruido → al digest";;
  IDLE:ALTA|IDLE:VALIOSA)     accion="PASA";   why="idle: buen momento para lo importante/valioso";;
  IDLE:RUIDO)                 accion="AGRUPA"; why="ruido → al digest aun en idle";;
  UNKNOWN:ALTA|UNKNOWN:VALIOSA) accion="DIFIERE";why="sensor stale → conservador, difiere lo no-crítico";;
  UNKNOWN:RUIDO)              accion="AGRUPA"; why="ruido → al digest";;
  *)                          accion="DIFIERE";why="fallback conservador";;
esac

# --- Registro shadow (NO actúa: solo recomienda + loguea) ---
mkdir -p "$(dirname "$LEDGER")"
python3 - "$LEDGER" "$now_iso" "$estado" "$ev" "$age" "$urg" "$razon" "$accion" "$why" "$TYPE" "$SOURCE" "$PRIO" "$TEXT" <<'PY'
import sys,json
(ledger,ts,estado,ev,age,urg,razon,accion,why,typ,source,prio,text)=sys.argv[1:14]
rec={"ts":ts,"mode":"shadow","attention":{"estado":estado,"evidencia":ev,"age_s":int(age)},
     "notif":{"type":typ,"source":source,"prio":prio,"text":text[:280]},
     "decision":{"urgencia":urg,"razon_urg":razon,"accion":accion,"por_que":why}}
open(ledger,"a",encoding="utf-8").write(json.dumps(rec,ensure_ascii=False)+"\n")
print(json.dumps(rec["decision"],ensure_ascii=False))
PY
echo "[focus-gate SHADOW] estado=$estado urg=$urg => $accion  ($why)" >&2
