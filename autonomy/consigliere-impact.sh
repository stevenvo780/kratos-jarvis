#!/usr/bin/env bash
# consigliere-impact.sh — APRENDIZAJE SIN RITUAL (grieta #2 de Jarvis: el verdict no puede
# depender de que Steven apriete 👍/👎 cada día — eso muere en 2 semanas). En vez de pedir feedback,
# MIDE si el consejo MUEVE a Steven: rastrea las métricas accionables (commits sin push, repos
# solo-local) en el tiempo. Bajaron tras avisar → consejo ÚTIL (actuó). Siguen igual N días →
# IGNORADO (deja de insistir, baja a AGRUPA). Verdict IMPLÍCITO por comportamiento, no por botón.
# Read-only sobre host-vitals; escribe su estado + calibración. Rutas overridables (lección).
# Pensado para timer diario. Uso: consigliere-impact.sh
set -uo pipefail
MEM=/datos/claw-config/clawd/memory
export HV="${HOST_VITALS:-$MEM/host-vitals.json}"
export ST="${IMPACT_STATE:-$MEM/consigliere-impact-state.json}"
export CAL="${CAL:-$MEM/consigliere-calibration.json}"
export DAYS_IGNORED="${DAYS_IGNORED:-3}"
export NOW="$(date +%s)"
[ -f "$HV" ] || { echo "sin host-vitals"; exit 2; }

python3 <<'PY'
import os,json,time
HV,ST,CAL=os.environ["HV"],os.environ["ST"],os.environ["CAL"]
DAYS=float(os.environ["DAYS_IGNORED"]); NOW=int(os.environ["NOW"])
def load(p,d):
    try: return json.load(open(p,encoding="utf-8"))
    except Exception: return d
hv=load(HV,{}); g=hv.get("git_riesgo",{}) or {}
state=load(ST,{}); cal=load(CAL,{"clases":{}}); cal.setdefault("clases",{})
# métricas accionables y su clase de calibración
METRICS={"unpushed":g.get("commits_sin_pushear_total"),
         "repos_sin_upstream":g.get("repos_sin_upstream")}
out=[]
for m,cur in METRICS.items():
    if not isinstance(cur,(int,float)): continue
    klass=f"infra:{m}"
    s=state.get(m)
    if not s:
        state[m]={"flagged":cur,"flagged_ts":NOW,"last":cur}; out.append(f"{m}={cur}: baseline (primera vez)"); continue
    flagged=s["flagged"]; age_d=(NOW-s["flagged_ts"])/86400.0
    verdict="pendiente"
    c=cal["clases"].setdefault(klass,{"util":0,"ruido":0,"cap":None})
    if flagged>0 and cur <= flagged*0.7:
        verdict=f"ACTUÓ (útil): {flagged}→{cur}"; c["util"]=c.get("util",0)+1
        if c["util"]>c.get("ruido",0): c["cap"]=None
        s["flagged"]=cur; s["flagged_ts"]=NOW           # re-baseline tras actuar
    elif cur>=flagged and age_d>=DAYS:
        verdict=f"IGNORADO {age_d:.1f}d (ruido): sigue en {cur}"; c["ruido"]=c.get("ruido",0)+1
        if c["ruido"]>=2 and c["util"]<c["ruido"]: c["cap"]="AGRUPA"
        s["flagged_ts"]=NOW                              # no re-disparar cada corrida
    s["last"]=cur; state[m]=s
    out.append(f"{m}={cur} (flagged {flagged}, {age_d:.1f}d) → {verdict} [clase {klass}: util={c['util']} ruido={c['ruido']} cap={c['cap']}]")
json.dump(state,open(ST,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
json.dump(cal,open(CAL,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
print("[impact] verdict implícito por comportamiento (sin pedir botón):")
for line in out: print("  "+line)
PY
