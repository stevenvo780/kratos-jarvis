#!/usr/bin/env bash
# decision-harvest.sh — captura DECISIONES, no estado (limitación #5 de Jarvis: "solo veo
# estado, no decisiones"). Recoge los MENSAJES de commit recientes/unpushed por frente, con
# procedencia perfecta (repo, hash, autor, fecha). Es el feed de cambio-de-SIGNIFICADO que el
# órgano 2 del Consigliere cruza contra el grafo de compromisos. Read-only; nada hacia afuera.
# Salida: ~/clawd/memory/decision-feed.json
set -uo pipefail
export WS="${WS:-/datos/workspaces}"
export OUT="${OUT:-/datos/claw-config/clawd/memory/decision-feed.json}"
export SINCE="${SINCE:-21 days ago}"
export MAXC="${MAXC:-12}"
export NOW_ISO="$(date -Is)"

python3 <<'PY'
import subprocess, json, os, glob
WS, OUT = os.environ["WS"], os.environ["OUT"]
SINCE, MAXC = os.environ["SINCE"], int(os.environ["MAXC"])
US, RS = "\x1f", "\x1e"
def git(r,*a,timeout=8):
    try: return subprocess.run(["git","-C",r,*a],capture_output=True,text=True,timeout=timeout).stdout
    except Exception: return ""
repos=set()
for depth in range(2,6):
    for p in glob.glob(os.path.join(WS,*(["*"]*depth),".git")):
        if os.path.isdir(p): repos.add(os.path.dirname(p))
records=[]
for r in sorted(repos):
    rel=os.path.relpath(r,WS); front=rel.split(os.sep)[0]
    branch=git(r,"rev-parse","--abbrev-ref","HEAD").strip()
    unp=set(x for x in git(r,"rev-list","@{u}..HEAD").split() if x)
    raw=git(r,"log",f"--since={SINCE}","-n",str(MAXC),
            f"--pretty=format:%H{US}%an{US}%aI{US}%s{US}%b{RS}")
    for block in raw.split(RS):
        block=block.strip("\n")
        if not block.strip(): continue
        p=block.split(US)
        if len(p)<4: continue
        h=p[0]
        records.append({"front":front,"repo":rel,"branch":branch,"hash":h[:10],
                        "unpushed":h in unp,"author":p[1],"date":p[2],
                        "subject":p[3].strip(),"body":(p[4].strip()[:500] if len(p)>4 else "")})
records.sort(key=lambda x:x["date"],reverse=True)
records=records[:120]
por_frente={}
for rec in records: por_frente[rec["front"]]=por_frente.get(rec["front"],0)+1
out={"ts":os.environ["NOW_ISO"],"since":SINCE,"total":len(records),
     "por_frente":por_frente,"decisiones":records}
json.dump(out,open(OUT,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
print(f"[decision-harvest] {len(records)} decisiones de {len(por_frente)} frentes -> {OUT}")
for f,n in sorted(por_frente.items(),key=lambda x:-x[1]): print(f"  {f}: {n}")
# muestra las 5 decisiones más recientes (significado, no churn)
print("--- 5 más recientes ---")
for rec in records[:5]:
    tag="⤴unpushed" if rec["unpushed"] else "pushed"
    print(f"  [{rec['front']}] {rec['date'][:10]} {rec['hash']} ({tag}) {rec['subject'][:70]}")
PY
