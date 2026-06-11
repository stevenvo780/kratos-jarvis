#!/usr/bin/env bash
# noche-status.sh — MONITOR de un vistazo (pedido por Steven). Estado de claw + watchdogs +
# timers + Consigliere shadow + lo construido esta noche. Read-only, sin efectos. Corré cuando
# quieras: /datos/claw-voice/noche-status.sh
set -uo pipefail
MEM=/datos/claw-config/clawd/memory
c_green=$'\e[32m'; c_red=$'\e[31m'; c_yel=$'\e[33m'; c_dim=$'\e[2m'; c_b=$'\e[1m'; c_0=$'\e[0m'
ok(){ printf "%s✓%s" "$c_green" "$c_0"; }; bad(){ printf "%s✗%s" "$c_red" "$c_0"; }

echo "${c_b}═══ MONITOR NOCTURNO · $(TZ=America/Bogota date '+%a %d/%m %H:%M') ═══${c_0}"

# claw
H=$(curl -s -m4 http://127.0.0.1:18789/health 2>/dev/null)
R=$(docker inspect claw --format '{{.RestartCount}}' 2>/dev/null)
UP=$(docker inspect claw --format '{{.State.StartedAt}}' 2>/dev/null | cut -dT -f1,2 | sed 's/T/ /;s/\..*//')
if printf '%s' "$H" | grep -q '"live"'; then echo "$(ok) claw VIVO  restarts=${R:-?}  up_desde=${UP:-?}"; else echo "$(bad) claw NO responde  restarts=${R:-?}"; fi

# watchdogs + timers (user)
echo "${c_dim}── watchdogs & timers ──${c_0}"
for t in claw-heal.timer claw-heartbeat.timer host-vitals.timer focus-guard-state.timer consigliere-pulse.timer loop-liveness.timer consigliere-verdict-drain.timer consigliere-impact.timer; do
  if systemctl --user is-active "$t" >/dev/null 2>&1; then
    nxt=$(systemctl --user list-timers "$t" --no-pager 2>/dev/null | awk 'NR==2{print $1,$2,$3}')
    printf "  $(ok) %-28s next=%s\n" "$t" "${nxt:-?}"
  else
    # algunos watchdogs son .service sin timer
    systemctl --user is-active "${t%.timer}.service" >/dev/null 2>&1 && printf "  $(ok) %-28s (service)\n" "${t%.timer}" || printf "  ${c_yel}·${c_0} %-28s inactivo\n" "$t"
  fi
done
# context-guard debe seguir OFF
if systemctl --user is-enabled claw-context-guard.timer >/dev/null 2>&1; then echo "  $(bad) claw-context-guard ENABLED (¡debe estar OFF!)"; else echo "  $(ok) claw-context-guard OFF (correcto)"; fi

# Consigliere shadow
echo "${c_dim}── Consigliere (shadow, no envía nada) ──${c_0}"
fg=$([ -f "$MEM/focus-gate-shadow.jsonl" ] && wc -l < "$MEM/focus-gate-shadow.jsonl" || echo 0)
pu=$([ -f "$MEM/consigliere-pulse-shadow.jsonl" ] && wc -l < "$MEM/consigliere-pulse-shadow.jsonl" || echo 0)
br=$([ -f "$MEM/consigliere-brain-shadow.jsonl" ] && wc -l < "$MEM/consigliere-brain-shadow.jsonl" || echo 0)
dd=$([ -f "$MEM/decision-deltas-v0.json" ] && python3 -c "import json;print(len(json.load(open('$MEM/decision-deltas-v0.json')).get('deltas',[])))" 2>/dev/null || echo 0)
echo "  gate-ledger=$fg  pulse-ledger=$pu  brain-ledger=$br  decision-deltas=$dd"
# lazo de aprendizaje: calibración + veredictos + disparo de graduación
if [ -f "$MEM/consigliere-calibration.json" ]; then
  python3 -c "
import json
c=json.load(open('$MEM/consigliere-calibration.json')).get('clases',{})
if c:
  capped=[k for k,v in c.items() if v.get('cap')]
  print('  aprendizaje: %d clases calibradas%s'%(len(c),(' | capadas: '+', '.join(capped)) if capped else ''))
" 2>/dev/null
fi
inbox=$([ -f "$MEM/verdicts-inbox.jsonl" ] && wc -l < "$MEM/verdicts-inbox.jsonl" || echo 0)
[ "$inbox" -gt 0 ] && echo "  ⚑ $inbox veredicto(s) pendientes en inbox (se drenan cada 10min)"
[ -x /datos/claw-voice/graduation-shot.sh ] && echo "  🎓 graduation-shot listo (corré: TARGET=<chatId> graduation-shot.sh --send)"
if [ -f "$MEM/host-vitals.json" ]; then
  python3 -c "
import json,time
d=json.load(open('$MEM/host-vitals.json'))
age=int(time.time())-d.get('ts_epoch',0)
al=d.get('alertas',[])
print('  host-vitals: edad %dm | alertas %d %s'%(age//60,len(al),al if al else ''))
g=d.get('git_riesgo',{}); print('  git-riesgo: %s sin pushear / %s repos solo-local'%(g.get('commits_sin_pushear_total','?'),g.get('repos_sin_upstream','?')))
bks=d.get('backups',{}).get('servicios',[]); print('  backups:', ', '.join('%s=%sh'%(b['servicio'],b['edad_h']) for b in bks))
" 2>/dev/null
fi

# Construido esta noche
echo "${c_dim}── construido esta noche (scripts nuevos/tocados) ──${c_0}"
find /datos/claw-voice -maxdepth 1 -name '*.sh' -mmin -300 2>/dev/null -printf '  %f (%TH:%TM)\n' | sort || true

# LOG
echo "${c_dim}── últimas líneas del LOG ──${c_0}"
grep -E '^- [0-9]' /datos/claw-voice/consigliere-build.md 2>/dev/null | tail -3 | sed 's/^/  /'
echo "${c_dim}(cómo usar todo: /datos/claw-voice/MANUAL-JARVIS.md · detalle: consigliere-build.md)${c_0}"
