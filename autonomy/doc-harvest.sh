#!/usr/bin/env bash
# doc-harvest.sh — primera fuente NO-git ratificada para el órgano 2 (wedge de la limitación #6).
# Cosecha MARKDOWN commiteado y decision-laden de los repos del workspace (docs de
# arquitectura, decisiones/ADR, READMEs). Es decisión RATIFICADA (Steven eligió commitearla),
# legible sin pipeline nuevo, sin whisper, sin acción hacia afuera. procedencia=ratificado.
# Solo docs versionados (git ls-files) y modificados recientemente; read-only.
# Salida: ~/clawd/memory/doc-feed.json
set -uo pipefail
export WS="${WS:-/datos/workspaces}"
export OUT="${OUT:-/datos/claw-config/clawd/memory/doc-feed.json}"
export SINCE_DAYS="${SINCE_DAYS:-45}"   # docs tocados en el último mes y medio
export MAXLEN="${MAXLEN:-1200}"          # recorte por doc (extracto de decisión)
export NOW_ISO="$(date -Is)"

python3 <<'PY'
import subprocess, json, os, glob, re
WS, OUT = os.environ["WS"], os.environ["OUT"]
SINCE_DAYS, MAXLEN = int(os.environ["SINCE_DAYS"]), int(os.environ["MAXLEN"])
def git(r,*a,timeout=8):
    try: return subprocess.run(["git","-C",r,*a],capture_output=True,text=True,timeout=timeout).stdout
    except Exception: return ""
# repos
repos=set()
for depth in range(2,6):
    for p in glob.glob(os.path.join(WS,*(["*"]*depth),".git")):
        if os.path.isdir(p): repos.add(os.path.dirname(p))
# patrón de docs decision-laden (no cualquier .md)
DECISION_RE=re.compile(r'(arch|decision|adr|design|rfc|spec|doctrina|principi|readme|roadmap|strategy|estrategia|seguridad|threat|postmortem|retro)', re.I)
records=[]
for r in sorted(repos):
    rel=os.path.relpath(r,WS); front=rel.split(os.sep)[0]
    # solo .md VERSIONADOS (ratificados)
    tracked=[f for f in git(r,"ls-files","*.md","**/*.md").splitlines() if f.strip()]
    for f in tracked:
        base=os.path.basename(f)
        # filtra a docs de decisión por ruta/nombre, o md en carpetas docs/
        if not (DECISION_RE.search(f) or "/docs/" in f.lower()): continue
        # fecha del último commit que tocó el doc (ratificación) + edad
        dt=git(r,"log","-1","--format=%aI","--",f).strip()
        if not dt: continue
        # filtro temporal por días
        days=git(r,"log","-1",f"--since={SINCE_DAYS} days ago","--format=%h","--",f).strip()
        if not days: continue   # no tocado en la ventana
        path=os.path.join(r,f)
        try: txt=open(path,encoding="utf-8",errors="replace").read()
        except Exception: continue
        # extracto: título + primeras líneas significativas (la decisión suele estar arriba)
        lines=[l.rstrip() for l in txt.splitlines()]
        head=[l for l in lines if l.strip()][:40]
        extract="\n".join(head)[:MAXLEN]
        subj=next((l.lstrip("# ").strip() for l in lines if l.startswith("#")), base)
        author=git(r,"log","-1","--format=%an","--",f).strip()
        records.append({"front":front,"repo":rel,"doc":f,"subject":subj[:120],
                        "fecha_ratif":dt,"author":author,"procedencia":"ratificado",
                        "cita":f"doc:{rel}/{f}","extracto":extract})
records.sort(key=lambda x:x["fecha_ratif"],reverse=True)
records=records[:60]
por_frente={}
for rec in records: por_frente[rec["front"]]=por_frente.get(rec["front"],0)+1
out={"ts":os.environ["NOW_ISO"],"since_days":SINCE_DAYS,"total":len(records),
     "por_frente":por_frente,"procedencia":"ratificado","docs":records}
json.dump(out,open(OUT,"w",encoding="utf-8"),ensure_ascii=False,indent=2)
print(f"[doc-harvest] {len(records)} docs ratificados de {len(por_frente)} frentes -> {OUT}")
for f,n in sorted(por_frente.items(),key=lambda x:-x[1]): print(f"  {f}: {n}")
print("--- 6 más recientes ---")
for rec in records[:6]:
    print(f"  [{rec['front']}] {rec['fecha_ratif'][:10]} {rec['doc']}  «{rec['subject'][:55]}»")
PY
