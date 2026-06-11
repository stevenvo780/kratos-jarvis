#!/usr/bin/env bash
# ===========================================================================
# claw-context-guard.sh — evita el "colapso por contexto" de las conversaciones.
#
# PROBLEMA (confirmado 2026-06-09): las sesiones conversacionales con backend
# claude-cli se RESUMEN indefinidamente. OpenClaw acumula tokens en su store
# (agents/<id>/sessions/sessions.json). Cuando totalTokens supera la ventana
# del modelo (contextTokens), el resume falla y la conversación queda MUDA
# ("colapsada por contexto") — y a diferencia del harness-watchdog, este fallo
# NO emite MissingAgentHarnessError ni SIGTERM, así que nada lo curaba: el chat
# quedaba sin responder por horas. Caso real: telegram:group:-5044661837 llegó a
# 1168636/1048576 tokens (111%).
#
# Para el runtime claude-cli OpenClaw no puede compactar la sesión remota; la
# única defensa fiable es ROTAR: borrar el entry del store ANTES de que reviente,
# para que el próximo mensaje arranque una sesión fresca (se re-envía el system
# prompt del canal, que vive en openclaw.json, no en la sesión).
#
# Este guard: detecta sesiones conversacionales (group/direct) por encima de
# THRESH% de su ventana, las rota (stop -> quita entry + archiva transcript ->
# start) con cooldown, y avisa. Complementa a claw-heal-watchdog.sh.
#
# systemd --user timer. Canónico: repo red-servidores scripts/.
# ===========================================================================
set -uo pipefail
CTR="${CTR:-claw}"
THRESH="${THRESH:-85}"                 # % de ventana de contexto a partir del cual rotar
KINDS="${KINDS:-group direct}"         # tipos de sesión a vigilar (resume-based)
COOLDOWN="${COOLDOWN:-600}"            # no rotar más de 1 vez cada 10 min
STATE="${STATE:-${XDG_RUNTIME_DIR:-/tmp}/claw-context-guard.last}"
HEAL_STATE="${HEAL_STATE:-${XDG_RUNTIME_DIR:-/tmp}/claw-heal.last}"
CFG_BASE="${CFG_BASE:-/datos/claw-config/.openclaw/agents}"  # host: .../<agentId>/sessions/

# Solo actuar si el contenedor está CORRIENDO (no pelear con un stop manual).
[ "$(docker inspect -f '{{.State.Running}}' "$CTR" 2>/dev/null)" = "true" ] || exit 0

# Detectar ofensores leyendo los STORES del host directamente (el CLI
# `openclaw sessions list` se cuelga vía docker exec no-interactivo: hace un
# fetch "fresh" de tokens al gateway que bloquea). El store crudo ya trae
# chatType/totalTokens/contextTokens por entry, así que no necesitamos el CLI.
# Imprime "<agentId>\t<key>\t<sessionId>\t<pct>" por línea.
offenders="$(THRESH="$THRESH" KINDS="$KINDS" CFG_BASE="$CFG_BASE" python3 -c '
import json,os,glob
th=float(os.environ["THRESH"]); kinds=set(os.environ["KINDS"].split())
base=os.environ["CFG_BASE"]
for store in glob.glob(os.path.join(base,"*","sessions","sessions.json")):
    agent=store.split(os.sep)[-3]
    try: d=json.load(open(store))
    except Exception: continue
    if not isinstance(d,dict): continue
    for key,ent in d.items():
        if not isinstance(ent,dict): continue
        if ent.get("chatType") not in kinds: continue
        ctx=ent.get("contextTokens") or 0; tot=ent.get("totalTokens") or 0
        if not ctx: continue
        pct=100.0*tot/ctx
        if pct>=th:
            print("%s\t%s\t%s\t%.0f"%(agent,key,ent.get("sessionId",""),pct))
' 2>/dev/null)"

[ -n "$offenders" ] || exit 0

# Cooldown
now="$(date +%s)"; last="$(cat "$STATE" 2>/dev/null || echo 0)"
if [ $((now - last)) -lt "$COOLDOWN" ]; then
  logger -t claw-context-guard "ofensores detectados, en cooldown ($((now-last))s):"$'\n'"$offenders"
  exit 0
fi
echo "$now" > "$STATE"

logger -t claw-context-guard "ROTANDO sesiones sobre ${THRESH}%:"$'\n'"$offenders"

# stop -> editar stores (quitar entries + archivar transcripts) -> start
docker stop "$CTR" >/dev/null 2>&1
ts="$(date +%Y%m%dT%H%M%S)"
printf '%s\n' "$offenders" | while IFS=$'\t' read -r agent key sid pct; do
  [ -n "$key" ] || continue
  store="$CFG_BASE/$agent/sessions/sessions.json"
  [ -f "$store" ] || continue
  KEY="$key" python3 -c '
import json,sys,os
store=sys.argv[1]; key=os.environ["KEY"]
d=json.load(open(store))
d.pop(key,None)
tmp=store+".tmp"
json.dump(d,open(tmp,"w"),ensure_ascii=False,indent=2)
os.chmod(tmp,0o600); os.replace(tmp,store)
' "$store"
  tdir="$CFG_BASE/$agent/sessions"
  [ -n "$sid" ] && [ -f "$tdir/$sid.jsonl" ] && mv "$tdir/$sid.jsonl" "$tdir/$sid.jsonl.deleted.$ts" 2>/dev/null
done

# Evitar que el harness-watchdog reaccione al SIGTERM de este stop
date +%s > "$HEAL_STATE" 2>/dev/null || true

docker start "$CTR" >/dev/null 2>&1
command -v notify-send >/dev/null 2>&1 && \
  notify-send -a "Claw" -t 6000 "Claw 🐾" "Roté conversación(es) cerca del límite de contexto para que no se quedaran mudas." 2>/dev/null || true
