#!/usr/bin/env bash
# consigliere-verdict.sh — LAZO DE APRENDIZAJE (idea de Jarvis): cierra el loop oráculo→asesor.
# Steven califica un decision-delta (util|ruido|neutro) y eso CALIBRA la prioridad futura de esa
# CLASE de cruce. Una clase marcada "ruido" >=2 veces baja su techo a AGRUPA permanente: el
# consigliere deja de insistir con lo que a Steven no le sirve. Sin esto, cada órgano nuevo solo
# agrega voz a un sistema que no sabe escuchar.
# Uso: consigliere-verdict.sh <delta-id> <util|ruido|neutro>
#      consigliere-verdict.sh --show    (ver calibración actual)
set -uo pipefail
MEM=/datos/claw-config/clawd/memory
export CAT="${CAT:-$MEM/decision-deltas-v0.json}"
export CAL="${CAL:-$MEM/consigliere-calibration.json}"
export ID="${1:-}"; export V="${2:-}"
[ -n "$ID" ] || { echo "uso: consigliere-verdict.sh <delta-id> <util|ruido|neutro> | --show"; exit 2; }

python3 <<'PY'
import os, json, datetime
CAT,CAL,ID,V = os.environ["CAT"],os.environ["CAL"],os.environ["ID"],os.environ["V"]
def load(p,d):
    try: return json.load(open(p,encoding="utf-8"))
    except Exception: return d
cal=load(CAL,{"clases":{}})

if ID=="--show":
    cs=cal.get("clases",{})
    if not cs: print("(sin calibración aún)")
    for k,v in sorted(cs.items()): print(f"  {k}: util={v.get('util',0)} ruido={v.get('ruido',0)} cap={v.get('cap')}")
    raise SystemExit(0)

if V not in ("util","ruido","neutro"):
    print("veredicto inválido: usá util|ruido|neutro"); raise SystemExit(2)

cat=load(CAT,{"deltas":[]}); deltas=cat.get("deltas",[])
d=next((x for x in deltas if x.get("id")==ID),None)
if not d: print(f"no encontré delta '{ID}' en el catálogo"); raise SystemExit(1)

now=datetime.datetime.now().isoformat()
d["verdict"]=V; d["verdict_ts"]=now
# clase de cruce = tipo|compromiso (la unidad que se calibra)
klass=f"{d.get('tipo','?')}|{(d.get('compromiso',{}) or {}).get('cita','?')}"
d["class"]=klass
c=cal["clases"].setdefault(klass,{"util":0,"ruido":0,"cap":None})
if V in ("util","ruido"): c[V]=c.get(V,0)+1
# REGLA: ruido >=2 → techo AGRUPA permanente; si vuelve a ser util y supera al ruido, se libera
if c["ruido"]>=2 and c["util"]<c["ruido"]: c["cap"]="AGRUPA"
elif c["util"]>c["ruido"]: c["cap"]=None

json.dump(cat,open(CAT,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
json.dump(cal,open(CAL,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
print(f"[verdict] {ID} = {V} | clase '{klass}' → util={c['util']} ruido={c['ruido']} cap={c['cap']}")
if c["cap"]=="AGRUPA": print(f"  ⚑ clase capada: el consigliere ya no interrumpirá con cruces '{klass}' (a Steven no le sirven)")
PY
