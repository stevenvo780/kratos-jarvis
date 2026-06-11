#!/usr/bin/env bash
# claw-stability-digest.sh — resumen READ-ONLY de la estabilidad de claw.
# Uso: claw-stability-digest.sh [horas]   (default 12)
set -uo pipefail
CTR="${CTR:-claw}"
HRS="${1:-12}"
SINCE="${HRS}h"
SINCE_TS="$(date -d "-${HRS} hours" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date '+%Y-%m-%d %H:%M:%S')"

echo "🩺 Estabilidad de claw — últimas ${HRS}h"
docker inspect "$CTR" --format '  Running={{.State.Running}} | RestartCount(docker)={{.RestartCount}} | up desde {{.State.StartedAt}}' 2>/dev/null

logs="$(docker logs "$CTR" --since "$SINCE" 2>&1)"
sig=$(grep -c "received SIGTERM" <<<"$logs" 2>/dev/null); sig=${sig:-0}
rdy=$(grep -c "\[gateway\] ready" <<<"$logs" 2>/dev/null); rdy=${rdy:-0}
fail=$(grep -c "FailoverError" <<<"$logs" 2>/dev/null); fail=${fail:-0}
miss=$(grep -c "MissingAgentHarnessError" <<<"$logs" 2>/dev/null); miss=${miss:-0}
stall=$(grep -cE "stalled_agent_run|stalled session" <<<"$logs" 2>/dev/null); stall=${stall:-0}
noout=$(grep -c "no output for" <<<"$logs" 2>/dev/null); noout=${noout:-0}
echo "  Reinicios/arranques: SIGTERM=$sig ready=$rdy"
echo "  Errores: FailoverError=$fail · MissingAgentHarness=$miss · stalls=$stall · no-output-kills=$noout"

grep -oE "live session turn: .*durationMs=[0-9]+" <<<"$logs" | grep -oE "durationMs=[0-9]+" | cut -d= -f2 | python3 -c "
import sys, statistics
xs=sorted(int(x) for x in sys.stdin if x.strip())
if xs:
    n=len(xs); p95=xs[min(n-1,int(n*0.95))]
    print(f'  Turnos Claude: {n} · mediana {statistics.median(xs)/1000:.1f}s · p95 {p95/1000:.1f}s · max {max(xs)/1000:.1f}s')
else:
    print('  Turnos Claude: 0 en la ventana')
" 2>/dev/null

heal=$(journalctl -t claw-heal --since "$SINCE_TS" 2>/dev/null | grep -c "AUTO-HEAL"); heal=${heal:-0}
guard=$(journalctl --user -u claw-context-guard.service --since "$SINCE_TS" 2>/dev/null | grep -c "ROTANDO"); guard=${guard:-0}
echo "  Watchdogs actuaron: AUTO-HEAL=$heal · context-guard rotaciones=$guard"

# Desde el arranque actual (post-fix): cuenta eventos solo desde StartedAt
started=$(docker inspect "$CTR" --format '{{.State.StartedAt}}' 2>/dev/null)
slogs="$(docker logs "$CTR" --since "$started" 2>&1)"
ss_miss=$(grep -c "MissingAgentHarnessError" <<<"$slogs"); ss_miss=${ss_miss:-0}
ss_noout=$(grep -c "no output for" <<<"$slogs"); ss_noout=${ss_noout:-0}
ss_fail=$(grep -c "FailoverError" <<<"$slogs"); ss_fail=${ss_fail:-0}
ss_allfail=$(grep -c "All models failed" <<<"$slogs"); ss_allfail=${ss_allfail:-0}
upmin=$(( ( $(date +%s) - $(date -d "$started" +%s 2>/dev/null || echo "$(date +%s)") ) / 60 ))
echo "  Desde el arranque actual (${upmin}min): MissingAgentHarness=$ss_miss · no-output=$ss_noout · fallo-total(all-models)=$ss_allfail · failovers-recuperados=$ss_fail"

# Veredicto por estado ACTUAL. Un FailoverError que se recupera vía fallback = sano
# (es el mecanismo funcionando). Lo grave: MissingAgentHarness, no-output kills, fallo total.
if [ "$ss_miss" -eq 0 ] && [ "$ss_noout" -eq 0 ] && [ "$ss_allfail" -eq 0 ]; then
  echo "  Veredicto: 🟢 ESTABLE (los failovers se recuperaron vía fallback chain; lo de la ventana es previo al fix de raíz)"
else
  echo "  Veredicto: 🟡 incidentes recientes — revisar"
fi
