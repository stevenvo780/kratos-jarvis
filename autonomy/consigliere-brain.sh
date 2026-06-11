#!/usr/bin/env bash
# consigliere-brain.sh — ÓRGANO 2 automatizado (el cerebro del Consigliere).
# Flujo: decision-harvest (cosecha decisiones) → decision-scope (solo NUEVAS) →
#   Jarvis razona contra el grafo de compromisos y emite decision-deltas (JSON) →
#   cada delta pasa por el focus-gate (atención) → ledger SHADOW. NO envía nada.
# ON-DEMAND: llama a Jarvis/opus, NO timerizar a alta frecuencia (candidato a 1×/día).
# Test/seed sin gastar: BRAIN_DELTAS_FILE=<json array> salta a Jarvis y usa esas deltas.
#
# Uso: consigliere-brain.sh [--commit]   (--commit = marca el backlog como analizado al final)
set -uo pipefail
MEM=/datos/claw-config/clawd/memory
FEED=$MEM/decision-feed.json
GRAPH=$MEM/consigliere-commitments-v0.json
CATALOG=${BRAIN_CATALOG:-$MEM/decision-deltas-v0.json}
LEDGER=${BRAIN_LEDGER:-$MEM/consigliere-brain-shadow.jsonl}
ASK=/datos/claw-voice/ask-jarvis.sh
GATE=/datos/claw-voice/focus-gate.sh
SCOPE=/datos/claw-voice/decision-scope.sh
HARVEST=/datos/claw-voice/decision-harvest.sh
COMMIT=0; [ "${1:-}" = "--commit" ] && COMMIT=1
now_iso=$(date -Is)

# 1) refrescar feed + ver nuevas
"$HARVEST" >/dev/null 2>&1 || true
nuevas=$("$SCOPE" --count 2>/dev/null | python3 -c "import sys,json;print(json.load(sys.stdin).get('nuevas',0))" 2>/dev/null || echo 0)

# 2) obtener deltas: de archivo inyectado (seed/test) o pidiéndoselas a Jarvis
DELTAS_RAW=""
if [ -n "${BRAIN_DELTAS_FILE:-}" ] && [ -f "$BRAIN_DELTAS_FILE" ]; then
  DELTAS_RAW="$(cat "$BRAIN_DELTAS_FILE")"
  echo "[brain] usando deltas inyectadas ($BRAIN_DELTAS_FILE) — no se llama a Jarvis"
elif [ "${nuevas:-0}" -gt 0 ]; then
  NUEVAS="$("$SCOPE" 2>/dev/null | python3 -c "
import sys,json
d=json.load(sys.stdin)['decisiones']
# compacto para el prompt
print(json.dumps([{'hash':x['hash'],'repo':x['repo'],'front':x['front'],'date':x['date'][:10],'subject':x['subject'],'body':x['body'][:300]} for x in d], ensure_ascii=False))
")"
  read -r -d '' P <<EOF || true
Sos el ÓRGANO 2 del Consigliere de Steven. Te paso DECISIONES nuevas (commits). Leé su grafo en ~/clawd/memory/consigliere-commitments-v0.json. Emití SOLO un array JSON (sin texto alrededor, sin markdown) de decision-deltas con este schema por item:
{"id":"dd-<hash>-<compromiso>","tipo":"CONTRADICCION|CONEXION|TENSION","procedencia":"ratificado|exploratorio|declarado","decision":{"cita":"commit:<hash>","repo":"...","fecha":"...","frase":"..."},"compromiso":{"cita":"compromiso:<id>","polo":"A|B","fuerza":"alta|media","frase":"..."},"veredicto":"...","confianza":"firme|tentativo","gate":{"prioridad":"ALTA|MEDIA|BAJA"}}
CONTRATO: citá o no va; fuerza media→confianza tentativo; CONTRADICCION solo si la decisión hace lo CONTRARIO del compromiso; si nada pega fuerte devolvé []. No manufactures nada.
PROCEDENCIA (peso de input): ratificado=aserción que Steven eligió fijar (commit, doc commiteado); exploratorio=pensado en voz alta (audio, borrador); declarado=afirmado explícito en charla. Los commits que te paso son TODOS ratificado.
PRIORIDAD: contradicción doctrinal histórica=MEDIA, contradicción irreversible+en-curso=ALTA, conexión/tensión=BAJA. REGLA DURA: un delta exploratorio nace con techo BAJA y NUNCA escala a alerta solo — necesita corroboración en una fuente ratificada.
DECISIONES NUEVAS:
$NUEVAS
EOF
  DELTAS_RAW="$("$ASK" -s agent:main:consigliere -t 290 "$P" 2>/dev/null)"
else
  echo "[brain] sin decisiones nuevas — el cerebro calla. (silencio honesto)"; exit 0
fi

# 3) parsear el array JSON (robusto: strip fences, substring [..])
DELTAS_JSON="$(printf '%s' "$DELTAS_RAW" | python3 -c "
import sys,re,json
t=sys.stdin.read().strip()
t=re.sub(r'^\`\`\`(json)?','',t).strip(); t=re.sub(r'\`\`\`$','',t).strip()
try: json.loads(t); print(t); sys.exit(0)
except Exception: pass
i,j=t.find('['),t.rfind(']')
if i>=0 and j>i:
    seg=t[i:j+1]
    try: json.loads(seg); print(seg); sys.exit(0)
    except Exception: pass
print('[]')
")"

# 4) cada delta → gate (atención) → registro; prioridad ALTA=high(→ALTA tier), resto=low(AGRUPA)
CATALOG="$CATALOG" LEDGER="$LEDGER" GATE="$GATE" NOW="$now_iso" python3 - "$DELTAS_JSON" <<'PY'
import sys, json, os, subprocess
deltas=json.loads(sys.argv[1]) if sys.argv[1].strip() else []
CATALOG,LEDGER,GATE,NOW=os.environ["CATALOG"],os.environ["LEDGER"],os.environ["GATE"],os.environ["NOW"]
# LAZO DE APRENDIZAJE: leer calibración (clases que Steven marcó "ruido" >=2 → techo AGRUPA)
CAL=os.environ.get("BRAIN_CAL") or os.path.join(os.path.dirname(CATALOG),"consigliere-calibration.json")
try: calib=json.load(open(CAL,encoding="utf-8")).get("clases",{})
except Exception: calib={}
summ={"PASA":0,"DIFIERE":0,"AGRUPA":0}; rows=[]
for d in deltas:
    prio_map={"ALTA":"high","MEDIA":"low","BAJA":"low"}
    prioridad=(d.get("gate",{}) or {}).get("prioridad","BAJA")
    proc=d.get("procedencia","ratificado")
    capped=False; calib_capped=False
    # CONTRATO de procedencia: exploratorio nace con techo BAJA y nunca escala solo
    if proc=="exploratorio" and prioridad!="BAJA":
        prioridad="BAJA"; capped=True
    # CALIBRACIÓN: si la clase de este cruce fue marcada ruido por Steven → techo AGRUPA
    klass=f"{d.get('tipo','?')}|{(d.get('compromiso',{}) or {}).get('cita','?')}"
    if (calib.get(klass,{}) or {}).get("cap")=="AGRUPA" and prioridad!="BAJA":
        prioridad="BAJA"; calib_capped=True
    prio=prio_map.get(prioridad,"low")
    txt=f"{d.get('tipo','')}: {d.get('veredicto','')}"
    r=subprocess.run([GATE,"--type",f"decision:{d.get('tipo','')}","--text",txt,"--prio",prio],
                     capture_output=True,text=True)
    try: dec=json.loads(r.stdout.strip().splitlines()[-1])
    except Exception: dec={"accion":"AGRUPA","por_que":"gate sin salida"}
    acc=dec.get("accion","AGRUPA"); summ[acc]=summ.get(acc,0)+1
    rows.append({"delta":d,"procedencia":proc,"capped_por_procedencia":capped,"capped_por_calibracion":calib_capped,"gate":dec})
# catálogo (overwrite con schema+deltas) + ledger (append corrida)
json.dump({"ts":NOW,"schema_version":"v0","deltas":deltas},open(CATALOG,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
with open(LEDGER,"a",encoding="utf-8") as f:
    f.write(json.dumps({"ts":NOW,"mode":"shadow","resumen":summ,"items":rows},ensure_ascii=False)+"\n")
print(f"[brain SHADOW] {len(deltas)} decision-delta(s) → PASA={summ['PASA']} DIFIERE={summ['DIFIERE']} AGRUPA={summ['AGRUPA']}")
for x in rows:
    d,g=x["delta"],x["gate"]; cap=" [CAP procedencia→BAJA]" if x.get("capped_por_procedencia") else ""
    print(f"  · [{g.get('accion')}] {d.get('tipo')} ({x.get('procedencia')}){cap} {d.get('decision',{}).get('cita','')} ↔ {d.get('compromiso',{}).get('cita','')} ({d.get('confianza','')})")
    print(f"      {d.get('veredicto','')[:140]}")
PY

# 5) marcar backlog analizado si se pidió
if [ "$COMMIT" -eq 1 ]; then "$SCOPE" --commit >/dev/null 2>&1 && echo "[brain] backlog marcado como analizado"; fi
