#!/usr/bin/env bash
# semantic-recall.sh — MEMORIA SEMÁNTICA local del Consigliere. Embeddings (nomic-embed-text,
# GPU local, gratis) del grafo de compromisos + decision-deltas → recupera por SIGNIFICADO
# (no keyword) el compromiso/precedente más parecido a una decisión nueva. Le da al consigliere
# recall conceptual: "esto se parece a tu compromiso A2 y al precedente dd-...". Cero gasto.
# Uso:
#   semantic-recall.sh --index            # construye/refresca el índice
#   semantic-recall.sh "texto decisión"   # top-K compromisos/precedentes más parecidos
set -uo pipefail
export MEM=/datos/claw-config/clawd/memory
export GRAPH=$MEM/consigliere-commitments-v0.json
export DELTAS=$MEM/decision-deltas-v0.json
export INDEX=$MEM/memory-embeddings.json
export MODEL=nomic-embed-text
export OLLAMA=http://127.0.0.1:11434
export K=${K:-4}
export QUERY="${1:-}"
[ -n "$QUERY" ] || { echo "uso: semantic-recall.sh --index | \"texto de la decisión\""; exit 2; }

python3 <<'PY'
import os, json, urllib.request
MEM,GRAPH,DELTAS,INDEX,MODEL,OLLAMA = (os.environ[k] for k in ("MEM","GRAPH","DELTAS","INDEX","MODEL","OLLAMA"))
K=int(os.environ["K"]); QUERY=os.environ["QUERY"]

def embed(text):
    body=json.dumps({"model":MODEL,"prompt":text[:2000]}).encode()
    req=urllib.request.Request(OLLAMA+"/api/embeddings",data=body,headers={"Content-Type":"application/json"})
    with urllib.request.urlopen(req,timeout=30) as r: return json.loads(r.read())["embedding"]

def cos(a,b):
    s=sum(x*y for x,y in zip(a,b)); na=sum(x*x for x in a)**.5; nb=sum(y*y for y in b)**.5
    return s/(na*nb) if na and nb else 0.0

def collect_items():
    items=[]
    # compromisos: walk recursivo, todo dict con 'texto' (o 'text') es un compromiso
    def walk(o,key=""):
        if isinstance(o,dict):
            if o.get("texto") or o.get("text"):
                cid=o.get("id") or o.get("cita") or key
                txt=o.get("texto") or o.get("text")
                meta=f"[{o.get('fuerza','?')}] {o.get('cita','')}".strip()
                items.append({"id":str(cid),"kind":"compromiso","text":f"{txt} {meta}"})
            for k,v in o.items(): walk(v,k)
        elif isinstance(o,list):
            for i,v in enumerate(o): walk(v,f"{key}[{i}]")
    try: walk(json.load(open(GRAPH,encoding="utf-8")))
    except Exception as e: print(f"[warn] grafo: {e}")
    # decision-deltas
    try:
        dd=json.load(open(DELTAS,encoding="utf-8")).get("deltas",[])
        for d in dd:
            t=f"{d.get('tipo','')}: {d.get('veredicto','')} ({d.get('decision',{}).get('cita','')} ↔ {d.get('compromiso',{}).get('cita','')})"
            items.append({"id":d.get("id","dd"),"kind":"precedente","text":t})
    except Exception as e: print(f"[warn] deltas: {e}")
    return items

if QUERY=="--index":
    items=collect_items()
    for it in items: it["vec"]=embed(it["text"])
    json.dump({"model":MODEL,"items":items},open(INDEX,"w",encoding="utf-8"),ensure_ascii=False)
    kinds={}
    for it in items: kinds[it["kind"]]=kinds.get(it["kind"],0)+1
    print(f"[semantic-recall] índice construido: {len(items)} items {kinds} → {INDEX}")
else:
    if not os.path.exists(INDEX):
        print("[semantic-recall] sin índice — corré: semantic-recall.sh --index"); raise SystemExit(1)
    idx=json.load(open(INDEX,encoding="utf-8"))
    qv=embed(QUERY)
    ranked=sorted(idx["items"],key=lambda it:cos(qv,it["vec"]),reverse=True)
    print(f'🔎 recall semántico para: "{QUERY[:70]}"')
    for it in ranked[:K]:
        print(f"  {cos(qv,it['vec']):.3f} [{it['kind']}] {it['id']}: {it['text'][:90]}")
PY
