#!/usr/bin/env bash
# consigliere-check.sh — Órgano 2 del Consigliere de Steven: razonador en puntos de decisión.
# Dada una DECISIÓN, la cruza contra el grafo de compromisos (grounded) y devuelve
# conexiones / tensiones / steelman CON CITAS, respetando el contrato (fuerza+vigencia).
# ON-DEMAND (no en loop, no martillea). Uso: consigliere-check.sh "decision"  |  -f archivo.txt
set -uo pipefail
GRAPH="${GRAPH:-/datos/claw-config/clawd/memory/consigliere-commitments-v0.json}"
DEC="${1:-}"
if [ "$DEC" = "-f" ]; then DEC="$(cat "${2:?archivo}")"; fi
[ -n "$DEC" ] || { echo "uso: consigliere-check.sh \"texto de la decision\" | -f archivo"; exit 1; }
[ -f "$GRAPH" ] || { echo "falta el grafo de compromisos: $GRAPH"; exit 1; }
G="$(cat "$GRAPH")"

read -r -d '' PROMPT <<EOF || true
Sos el CONSIGLIERE de Steven — no su asistente servil. Te doy su GRAFO DE COMPROMISOS (cada uno: texto, cita, fecha, fuerza, vigencia) y una DECISIÓN. Devolvele su propio pensamiento con la costura a la vista, GROUNDED.

CONTRATO (inviolable):
- NUNCA inventes un compromiso. Solo los del grafo.
- fuerza=alta → podés afirmarlo como su principio. fuerza=media → marcá la conexión como TENTATIVA ("parecés inclinarte a X, ¿lo sostenés?"), no como principio firme.
- Chequeá vigencia: si un compromiso fue superado, no lo uses para acusar.
- Cada afirmación cita archivo:sección + fecha. Sin cita, no va.
- Si no hay nada grounded, decilo honesto. No manufactures conexiones para impresionar.

Devolvé 3 secciones CORTAS:
1) CONEXIONES — dónde la decisión encarna/resuena un compromiso (priorizá puentes filosofía↔infra/negocio). Con cita.
2) TENSIONES — dónde contradice un compromiso. Las dos citas.
3) STEELMAN — el caso más fuerte por la opción que Steven parece descartar.

GRAFO DE COMPROMISOS:
$G

DECISIÓN A ANALIZAR:
$DEC
EOF

docker exec claw openclaw agent --agent main --session-key agent:main:consigliere \
  --model anthropic/claude-opus-4-8 --json -m "$PROMPT" 2>/dev/null | python3 -c "
import sys,json
try: print(json.load(sys.stdin)['result']['payloads'][0]['text'])
except Exception as e: print('[error razonador]', e)
"
