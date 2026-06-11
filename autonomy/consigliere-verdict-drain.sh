#!/usr/bin/env bash
# consigliere-verdict-drain.sh — cierra el lazo container→host. Cuando Steven reacciona a un
# delta en el chat, Jarvis (en el contenedor) solo APPENDEA una línea JSON a verdicts-inbox.jsonl
# (trivial, sin aritmética). Este drenador (host) lee el inbox y aplica cada veredicto con
# consigliere-verdict.sh (la lógica real de calibración), archiva lo procesado y vacía el inbox.
# Pensado para un timer en el host. Rutas overridables por env (lección: aislar tests).
# Uso: consigliere-verdict-drain.sh
set -uo pipefail
MEM=/datos/claw-config/clawd/memory
INBOX="${VERDICT_INBOX:-$MEM/verdicts-inbox.jsonl}"
DONE="${VERDICT_DONE:-$MEM/verdicts-processed.jsonl}"
VERDICT="${VERDICT_BIN:-/datos/claw-voice/consigliere-verdict.sh}"
[ -s "$INBOX" ] || { echo "[drain] inbox vacío o inexistente"; exit 0; }

n=0; bad=0
TMP="$(mktemp)"
while IFS= read -r line; do
  [ -n "$line" ] || continue
  read -r id v < <(printf '%s' "$line" | python3 -c "
import sys,json
try:
  d=json.load(sys.stdin); print(d.get('delta_id',''), d.get('verdict',''))
except Exception: print('','')
" 2>/dev/null)
  if [ -n "$id" ] && { [ "$v" = "util" ] || [ "$v" = "ruido" ] || [ "$v" = "neutro" ]; }; then
    if "$VERDICT" "$id" "$v" >/dev/null 2>&1; then
      echo "$line" >> "$DONE"; n=$((n+1)); echo "  ✓ $id = $v"
    else
      echo "$line" >> "$TMP"; bad=$((bad+1)); echo "  ✗ $id no aplicó (¿id inexistente?)"
    fi
  else
    echo "$line" >> "$TMP"; bad=$((bad+1)); echo "  ✗ línea inválida"
  fi
done < "$INBOX"
mv "$TMP" "$INBOX"   # quedan solo las líneas que NO se pudieron aplicar
echo "[drain] $n veredictos aplicados$([ $bad -gt 0 ] && echo ", $bad pendientes/inválidos")"
