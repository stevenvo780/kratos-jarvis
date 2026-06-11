#!/usr/bin/env bash
# focus-guard-state.sh — MI mitad del focus-guard (co-diseñado con Jarvis).
# Computa el estado de atención de Steven por ACTIVIDAD REAL y TIME-AWARE en los
# workspaces, y escribe attention-state.json que Jarvis lee (~/clawd/memory/).
# v2: churn time-aware (archivos tocados en últimos 20min) — corrige el falso
# positivo del churn estático (señalado por Jarvis). Sesga a DETECTAR flow
# (un falso negativo interrumpe deep work; un falso positivo lo rescata el TTL).
set -uo pipefail
WS=/datos/workspaces
OUT=/datos/claw-config/clawd/memory/attention-state.json
now=$(date +%s); now_iso=$(date -Is)
PRUNE='( -name node_modules -o -name .git -o -name .playwright-mcp -o -name dist -o -name .next -o -name __pycache__ -o -name .cache )'

# Señal TIME-AWARE: archivos tocados (mtime) en los últimos 20 min (excluye basura)
recent=$(timeout 35 find "$WS" -type d \( -name node_modules -o -name .git -o -name .playwright-mcp -o -name dist -o -name .next -o -name __pycache__ -o -name .cache \) -prune -o -type f -mmin -20 -print 2>/dev/null | wc -l)
recent=${recent:-0}

# Commits recientes (corroborador fuerte) + repo más activo
best_repo=""; best_commits=0; dirty_total=0
while IFS= read -r gitdir; do
  repo=$(dirname "$gitdir")
  c=$(timeout 5 git -C "$repo" log --since="20 minutes ago" --oneline 2>/dev/null | wc -l)
  ch=$(timeout 5 git -C "$repo" status --porcelain 2>/dev/null | wc -l)
  dirty_total=$((dirty_total + ch))
  if [ "${c:-0}" -gt "$best_commits" ]; then best_commits=$c; best_repo="${repo#"$WS"/}"; fi
done < <(find "$WS" -mindepth 2 -maxdepth 4 -type d -name .git 2>/dev/null)

devsrv=0
for c in ws-a ws-b ws-c ws-d; do
  docker exec "$c" pgrep -f "vite|next dev|nest start|pnpm.*dev|npm run dev|node.*dev" >/dev/null 2>&1 && devsrv=$((devsrv+1))
done

# Estado (sesgo a detectar flow; time-aware)
if [ "$best_commits" -ge 2 ]; then
  estado="FLOW"; ev="${best_commits} commits/20min en ${best_repo}"
elif [ "$recent" -ge 3 ]; then
  estado="FLOW"; ev="edicion activa: ${recent} archivos tocados en 20min$([ "$devsrv" -ge 1 ] && echo ' + dev server')"
elif [ "$best_commits" -ge 1 ] || [ "$recent" -ge 1 ] || [ "$devsrv" -ge 1 ]; then
  estado="ACTIVO"; ev="commits=${best_commits} recientes=${recent} devsrv=${devsrv}"
else
  estado="IDLE"; ev="sin actividad ws en 20min"
fi

mkdir -p "$(dirname "$OUT")"
cat > "$OUT" <<JSON
{"estado":"${estado}","evidencia":"${ev}","ws_commits_20m":${best_commits},"ws_churn":${recent},"ws_dirty_total":${dirty_total},"dev_servers":${devsrv},"ts":"${now_iso}","ts_epoch":${now},"fuente":"focus-guard-state.sh v2 (time-aware)"}
JSON
echo "${estado} :: ${ev}  (recientes=${recent}, dirty_total=${dirty_total}, devsrv=${devsrv})"
