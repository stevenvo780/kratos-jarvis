#!/usr/bin/env bash
# decision-prefilter.sh — TRIAJE con GPU LOCAL (gratis) antes de gastar opus en el órgano 2.
# Usa un modelo chico local (ollama) para puntuar DENSIDAD de cada decisión 0-3:
#   0=trivial (typo/format/wip/merge/bump) · 1=menor · 2=decisión real (cambia comportamiento)
#   3=arquitectónica/estratégica/seguridad. El cerebro (opus) solo razona densidad>=2 → ahorra
# plata + escala + aprovecha GPUs ociosas. Read-only salvo el archivo de salida.
# Uso: decision-prefilter.sh   (lee decision-feed.json, escribe decision-feed-scored.json)
set -uo pipefail
export FEED="${DECISION_FEED:-/datos/claw-config/clawd/memory/decision-feed.json}"
export OUT="${PREFILTER_OUT:-/datos/claw-config/clawd/memory/decision-feed-scored.json}"
export MODEL="${LOCAL_MODEL:-qwen2.5-coder:7b-32k}"
export OLLAMA="${OLLAMA_URL:-http://127.0.0.1:11434}"
export BATCH="${BATCH:-20}"
export LIMIT="${LIMIT:-0}"   # 0 = todas; >0 = primeras N (para test rápido)
[ -f "$FEED" ] || { echo "sin $FEED"; exit 2; }

python3 <<'PY'
import os, json, urllib.request, re
FEED,OUT,MODEL,OLLAMA,BATCH,LIMIT = os.environ["FEED"],os.environ["OUT"],os.environ["MODEL"],os.environ["OLLAMA"],int(os.environ["BATCH"]),int(os.environ["LIMIT"])
feed=json.load(open(FEED,encoding="utf-8"))
decs=feed.get("decisiones",[])
if LIMIT>0: decs=decs[:LIMIT]

def ask_local(items):
    # Formato simple (línea "i:score"): los modelos chicos lo siguen mucho mejor que JSON anidado.
    listado="\n".join(f'{i}. {d.get("subject","")[:120]}' for i,d in enumerate(items))
    prompt=('Para CADA commit devolvé una línea exactamente "indice:score". '
            'score: 0=trivial(typo,wip,bump,merge,format,lockfile), 1=menor, '
            '2=cambia comportamiento(feat/refactor/config), 3=arquitectonico/seguridad/estrategico. '
            'SOLO las lineas, nada mas.\n'
            f'COMMITS:\n{listado}')
    body=json.dumps({"model":MODEL,"prompt":prompt,"stream":False,
                     "options":{"temperature":0}}).encode()
    req=urllib.request.Request(OLLAMA+"/api/generate",data=body,headers={"Content-Type":"application/json"})
    with urllib.request.urlopen(req,timeout=180) as r:
        resp=json.loads(r.read())["response"]
    # parse robusto: toda pareja "i:score" (ignora fences ``` y texto suelto)
    return [{"i":int(m.group(1)),"d":int(m.group(2))} for m in re.finditer(r'(\d+)\s*:\s*([0-3])\b',resp)]

scored=0
for off in range(0,len(decs),BATCH):
    batch=decs[off:off+BATCH]
    try: res=ask_local(batch)
    except Exception as e: res=[]; print(f"  [warn] batch {off} falló: {e}")
    mp={int(x["i"]):int(x["d"]) for x in res if isinstance(x,dict) and "i" in x and "d" in x}
    for i,d in enumerate(batch):
        d["densidad"]=max(0,min(3,mp.get(i,2)))  # default 2 si el modelo no opinó (no perder señal)
        scored+=1

dist={0:0,1:0,2:0,3:0}
for d in decs: dist[d["densidad"]]=dist.get(d["densidad"],0)+1
a_opus=[d for d in decs if d["densidad"]>=2]
out={"ts":feed.get("ts"),"model_local":MODEL,"total":len(decs),
     "distribucion":dist,"a_opus":len(a_opus),"ahorro_pct":round(100*(1-len(a_opus)/max(1,len(decs)))),
     "decisiones":decs}
json.dump(out,open(OUT,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
print(f"[prefilter LOCAL {MODEL}] {len(decs)} triadas → densidad {dist}")
print(f"  a opus (densidad>=2): {len(a_opus)} | ahorro ~{out['ahorro_pct']}% de llamadas a opus")
print("  ejemplos densidad 3:")
for d in [x for x in decs if x['densidad']==3][:4]: print(f"    [{d['front']}] {d['subject'][:65]}")
print("  ejemplos densidad 0 (no van a opus):")
for d in [x for x in decs if x['densidad']==0][:4]: print(f"    [{d['front']}] {d['subject'][:65]}")
PY
