#!/usr/bin/env bash
# ask-jarvis.sh — canal robusto Claude Code <-> Jarvis (OpenClaw agent).
# Arregla el fallo de "output vacío": captura RAW a archivo, parsea defensivo,
# timeout configurable, no traga errores en silencio. Pensado para tareas largas
# (Jarvis usando tools reales) sin bloquear ni perder la respuesta parcial.
#
# Uso:
#   ask-jarvis.sh [-s SESSION] [-t TIMEOUT] [-m MODEL] "mensaje"
#   ask-jarvis.sh [-s SESSION] -f archivo.txt
# Defaults: SESSION=agent:main:colab-claude  TIMEOUT=600  MODEL=(default del agente)
set -uo pipefail
SESSION="agent:main:colab-claude"
TIMEOUT=600
MODEL=""
MSG=""
while [ $# -gt 0 ]; do
  case "$1" in
    -s) SESSION="$2"; shift 2;;
    -t) TIMEOUT="$2"; shift 2;;
    -m) MODEL="$2"; shift 2;;
    -f) MSG="$(cat "${2:?archivo}")"; shift 2;;
    *)  MSG="$1"; shift;;
  esac
done
[ -n "$MSG" ] || { echo "uso: ask-jarvis.sh [-s SESSION] [-t TIMEOUT] [-m MODEL] \"mensaje\" | -f archivo" >&2; exit 2; }

RAW="$(mktemp /tmp/jarvis-raw.XXXXXX.json)"
ERR="$(mktemp /tmp/jarvis-err.XXXXXX.log)"
MODEL_ARG=()
[ -n "$MODEL" ] && MODEL_ARG=(--model "$MODEL")

# Llamada con timeout; RAW = stdout, ERR = stderr (no se traga).
timeout "$TIMEOUT" docker exec claw openclaw agent --agent main \
  --session-key "$SESSION" "${MODEL_ARG[@]}" --json -m "$MSG" >"$RAW" 2>"$ERR"
RC=$?

if [ ! -s "$RAW" ]; then
  echo "[ask-jarvis] SIN RESPUESTA (rc=$RC). stderr:" >&2
  tail -5 "$ERR" >&2
  [ "$RC" -eq 124 ] && echo "[ask-jarvis] -> fue TIMEOUT a los ${TIMEOUT}s. Subí -t o partí la tarea." >&2
  rm -f "$RAW" "$ERR"; exit "$RC"
fi

python3 - "$RAW" <<'PY'
import sys, json
raw = open(sys.argv[1], encoding="utf-8", errors="replace").read().strip()

def extract(d):
    try:
        return d["result"]["payloads"][0]["text"]
    except Exception:
        for k in ("text", "message", "content"):
            if isinstance(d.get(k), str):
                return d[k]
    return None

text = None
# 1) blob entero (el gateway emite UN JSON pretty-printed multilínea — caso normal)
try:
    text = extract(json.loads(raw))
except Exception:
    pass
# 2) fallback: una línea JSON por evento (NDJSON) — última con texto
if not text:
    for line in reversed(raw.splitlines()):
        line = line.strip()
        if not line:
            continue
        try:
            t = extract(json.loads(line))
        except Exception:
            continue
        if t:
            text = t; break
if text:
    print(text)
else:
    print("[ask-jarvis] respuesta sin texto parseable; raw recortado:\n" + raw[:2000])
PY
rm -f "$RAW" "$ERR"
