#!/usr/bin/env bash
# workspace-hygiene.sh — reporta basura acumulada en /datos/workspaces (READ-ONLY,
# no borra nada). Previene la recurrencia del bloat (.playwright-mcp/node_modules)
# que rompió el sync a GDrive. Útil para que Jarvis avise cuándo limpiar.
# Uso: workspace-hygiene.sh [ruta]   (default /datos/workspaces)
set -uo pipefail
ROOT="${1:-/datos/workspaces}"
echo "🧹 Higiene de workspaces ($ROOT) — $(date '+%Y-%m-%d %H:%M')"
echo "  Total ocupado: $(timeout 30 du -sh "$ROOT" 2>/dev/null | cut -f1)"
echo "  Basura recuperable (segura de borrar — se regenera):"
total=0
for j in .playwright-mcp node_modules __pycache__ dist .next .cache .pytest_cache .mypy_cache .ruff_cache; do
  mapfile -t dirs < <(find "$ROOT" -type d -name "$j" -prune 2>/dev/null)
  cnt=${#dirs[@]}
  [ "$cnt" -eq 0 ] && continue
  sz=$(printf '%s\n' "${dirs[@]}" | timeout 45 xargs -d'\n' du -sb 2>/dev/null | awk '{s+=$1} END{print s+0}')
  total=$((total + ${sz:-0}))
  printf "    %-16s %3s dirs  ~%s\n" "$j" "$cnt" "$(numfmt --to=iec ${sz:-0} 2>/dev/null || echo "${sz}B")"
done
echo "  ── Total recuperable: ~$(numfmt --to=iec ${total:-0} 2>/dev/null || echo "${total}B")"
echo "  Archivos sueltos grandes (>100MB):"
timeout 40 find "$ROOT" -type f -size +100M 2>/dev/null \
  -not -path '*/node_modules/*' | head -8 | while read -r f; do
  printf "    %6s  %s\n" "$(du -h "$f" 2>/dev/null | cut -f1)" "${f#"$ROOT"/}"
done
echo "  (read-only; para limpiar .playwright-mcp con seguridad:"
echo "   find $ROOT -type d -name .playwright-mcp -prune -exec rm -rf {} + )"
