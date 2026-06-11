#!/usr/bin/env bash
# decision-scope.sh — NOVEDAD de decisiones para el órgano 2. El cerebro no debe re-razonar
# los 120 commits en cada corrida (costo + deltas repetidos). Selecciona solo las decisiones
# AÚN NO analizadas (por hash) y, tras razonarlas, las marca. Mismo principio de novedad que
# consigliere-delta, pero sobre cambio-de-SIGNIFICADO en vez de estado. Read-only salvo su estado.
#
# Uso:
#   decision-scope.sh            # imprime JSON de decisiones nuevas (NO marca)
#   decision-scope.sh --commit   # marca como analizadas TODAS las del feed actual
#   decision-scope.sh --count    # solo cuenta nuevas (rápido)
set -uo pipefail
FEED="${DECISION_FEED:-/datos/claw-config/clawd/memory/decision-feed.json}"
STATE="${ANALYZED_STATE:-/datos/claw-config/clawd/memory/consigliere-analyzed-hashes.json}"
MODE="${1:-peek}"
[ -f "$FEED" ] || { echo '{"error":"sin decision-feed.json — corré decision-harvest.sh"}'; exit 2; }

FEED="$FEED" STATE="$STATE" MODE="$MODE" python3 <<'PY'
import json, os
feed=json.load(open(os.environ["FEED"], encoding="utf-8"))
state_p=os.environ["STATE"]; mode=os.environ["MODE"]
analyzed=set()
if os.path.exists(state_p):
    try: analyzed=set(json.load(open(state_p, encoding="utf-8")).get("hashes", []))
    except Exception: analyzed=set()
decs=feed.get("decisiones", [])
nuevas=[d for d in decs if d.get("hash") not in analyzed]

if mode=="--commit":
    allh=sorted({d.get("hash") for d in decs} | analyzed)
    json.dump({"hashes":allh,"ts":feed.get("ts")}, open(state_p,"w",encoding="utf-8"), ensure_ascii=False, indent=2)
    print(f"[decision-scope] marcadas {len(decs)} del feed como analizadas (total memoria {len(allh)})")
elif mode=="--count":
    print(json.dumps({"nuevas":len(nuevas),"total_feed":len(decs),"ya_analizadas":len(analyzed)}, ensure_ascii=False))
else:
    por_frente={}
    for d in nuevas: por_frente[d["front"]]=por_frente.get(d["front"],0)+1
    print(json.dumps({"nuevas":len(nuevas),"por_frente":por_frente,"decisiones":nuevas}, ensure_ascii=False, indent=2))
PY
