#!/usr/bin/env bash
# host-vitals.sh — exportador READ-ONLY de salud del host kratos para Jarvis.
# Resuelve la ceguera de Jarvis a la capa física SIN darle shell en el host:
# publica métricas a un archivo que claw YA lee (~/clawd/memory dentro del contenedor
# == /datos/claw-config/clawd/memory en el host, mismo patrón que attention-state.json).
# Todo es no-privilegiado y best-effort: cada sonda con timeout y fallback "n/a".
# NO toca nada del sistema; solo LEE. Lo corre un timer systemd --user (usuario stev).
set -uo pipefail
OUT=/datos/claw-config/clawd/memory/host-vitals.json
now_iso=$(date -Is); now=$(date +%s)
g(){ timeout "${2:-6}" bash -c "$1" 2>/dev/null || true; }

LOAD=$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null || echo n/a)
CORES=$(nproc 2>/dev/null || echo 0)
UPTIME=$(uptime -p 2>/dev/null | sed 's/^up //' || echo n/a)
read -r MEMTOT MEMAVAIL < <(awk '/MemTotal/{t=$2}/MemAvailable/{a=$2}END{print t, a}' /proc/meminfo 2>/dev/null || echo "0 0")
MEM_USED_PCT=$([ "${MEMTOT:-0}" -gt 0 ] && echo $(( (MEMTOT-MEMAVAIL)*100/MEMTOT )) || echo 0)
MEM_TOT_GB=$([ "${MEMTOT:-0}" -gt 0 ] && echo $((MEMTOT/1024/1024)) || echo 0)

MDSTAT=$(g "grep -E 'md[0-9]|blocks|recovery|resync|raid' /proc/mdstat | head -20"); [ -z "$MDSTAT" ] && MDSTAT="(sin arrays md / no mdadm)"
DF=$(g "df -h --output=target,size,used,pcent / /datos /home 2>/dev/null | tail -n +1")
GPUS=$(g "nvidia-smi --query-gpu=name,temperature.gpu,utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null" 8); [ -z "$GPUS" ] && GPUS="n/a"
CPUTEMP=$(g "sensors -u 2>/dev/null | awk '/temp1_input|Tctl|Tdie|Package id 0/{print \$2; exit}'"); [ -z "$CPUTEMP" ] && CPUTEMP="n/a"

# Updates pendientes (no-root): checkupdates si está; si no, n/a (no sincronizamos la db)
UPDATES=$(g "command -v checkupdates >/dev/null && checkupdates 2>/dev/null | wc -l" 20); [ -z "$UPDATES" ] && UPDATES="n/a"

FAILED_SYS=$(g "systemctl --failed --no-legend --plain 2>/dev/null | awk '{print \$1}' | paste -sd, -"); [ -z "$FAILED_SYS" ] && FAILED_SYS=""
FAILED_USR=$(g "systemctl --user --failed --no-legend --plain 2>/dev/null | awk '{print \$1}' | paste -sd, -"); [ -z "$FAILED_USR" ] && FAILED_USR=""

# SMART: best-effort SIN sudo. Si pide privilegio, se marca y no se fuerza (respeta la limpieza de NOPASSWD pendiente).
SMART=""; SMART_NOTE=""
if command -v smartctl >/dev/null 2>&1; then
  for d in /dev/nvme0 /dev/nvme1 /dev/sda /dev/sdb /dev/sdc /dev/sdd; do
    [ -e "$d" ] || continue
    h=$(g "smartctl -H $d 2>/dev/null | grep -iE 'overall-health|SMART Health' | sed 's/.*: *//'")
    if [ -n "$h" ]; then SMART="${SMART}${d}=${h}; "
    else SMART_NOTE="smartctl requiere privilegio (no forzado)"; fi
  done
fi
[ -z "$SMART" ] && SMART="n/a"

DOCKER=$(g "docker ps --format '{{.Names}}={{.Status}}' 2>/dev/null | grep -E 'claw|ws-|miguel' | paste -sd' | ' -"); [ -z "$DOCKER" ] && DOCKER="n/a"

# --- Backups (read-only; unidades de sistema legibles sin root). Mitigante real del raid0. ---
BK=""
for svc in backup-to-nas restic-backup; do
  ts=$(systemctl show "$svc.service" -p ExecMainExitTimestamp --value 2>/dev/null)
  res=$(systemctl show "$svc.service" -p Result --value 2>/dev/null)
  ep=$(date -d "$ts" +%s 2>/dev/null || echo 0)
  if [ "${ep:-0}" -gt 0 ]; then ageh=$(( (now-ep)/3600 )); else ageh=-1; fi
  BK="${BK}${BK:+|}${svc};${ts:-n/a};${res:-n/a};${ageh}"
done

# --- Riesgo git: trabajo que vive SOLO en el array (sin pushear) o repos sin upstream ---
GITRISK=$(timeout 45 bash -c '
WS=/datos/workspaces; tot=0; na=0; nu=0; top=""
while read -r gd; do
  r=$(dirname "$gd"); rel=${r#"$WS"/}
  ahead=$(timeout 4 git -C "$r" rev-list --count @{u}..HEAD 2>/dev/null)
  if [ -z "$ahead" ]; then nu=$((nu+1)); continue; fi
  if [ "$ahead" -gt 0 ]; then na=$((na+1)); tot=$((tot+ahead)); top="${top}${top:+,}${rel}:${ahead}"; fi
done < <(find "$WS" -mindepth 2 -maxdepth 4 -type d -name .git 2>/dev/null)
echo "${tot}|${na}|${nu}|${top}"
' 2>/dev/null); [ -z "$GITRISK" ] && GITRISK="0|0|0|"

mkdir -p "$(dirname "$OUT")"
MDSTAT="$MDSTAT" DF="$DF" GPUS="$GPUS" SMART="$SMART" SMART_NOTE="$SMART_NOTE" \
FAILED_SYS="$FAILED_SYS" FAILED_USR="$FAILED_USR" DOCKER="$DOCKER" \
LOAD="$LOAD" CORES="$CORES" UPTIME="$UPTIME" MEM_USED_PCT="$MEM_USED_PCT" MEM_TOT_GB="$MEM_TOT_GB" \
CPUTEMP="$CPUTEMP" UPDATES="$UPDATES" BK="$BK" GITRISK="$GITRISK" NOW_ISO="$now_iso" NOW="$now" \
python3 <<'PY' > "$OUT"
import os, json
def lines(s): return [x for x in (s or "").splitlines() if x.strip()]
def gpus(s):
    out=[]
    for ln in lines(s):
        p=[x.strip() for x in ln.split(",")]
        if len(p)>=5:
            out.append({"name":p[0],"temp_c":p[1],"util_pct":p[2],"mem_used_mb":p[3],"mem_total_mb":p[4]})
    return out or s
e=os.environ
# --- Backups ---
backups=[]
for chunk in (e.get("BK","") or "").split("|"):
    if not chunk: continue
    p=chunk.split(";")
    if len(p)>=4:
        try: ageh=int(p[3])
        except: ageh=-1
        backups.append({"servicio":p[0],"ultimo":p[1],"resultado":p[2],
                        "edad_h":ageh,"stale":(ageh<0 or ageh>26)})
backup_block={"servicios":backups,
              "cubre":"/datos/workspaces (+ agents/shared, proyectos, Documentos) via restic (versionado, incl .git) y rsync→NAS",
              "nota":"el código pusheable está respaldado; exposición real del raid0 = solo cambios desde el último backup"}
# --- Riesgo git ---
gr=(e.get("GITRISK","") or "0|0|0|").split("|")
def i(x):
    try: return int(x)
    except: return 0
tot,na,nu = i(gr[0] if len(gr)>0 else 0), i(gr[1] if len(gr)>1 else 0), i(gr[2] if len(gr)>2 else 0)
topraw = gr[3] if len(gr)>3 else ""
tops=[]
for it in [x for x in topraw.split(",") if x]:
    if ":" in it:
        repo,n=it.rsplit(":",1); tops.append({"repo":repo,"ahead":i(n)})
tops.sort(key=lambda d:-d["ahead"]); tops=tops[:6]
git_block={"commits_sin_pushear_total":tot,"repos_con_unpushed":na,
           "repos_sin_upstream":nu,"top":tops,
           "nota":"unpushed vive en el array; respaldado por restic salvo lo creado tras el último backup. repos_sin_upstream = solo-local (ni GitHub ni backup remoto de su historia si no entran al restic)"}
# Señal de alerta agregada (para que el gate/consigliere la use)
alerts=[]
md=e.get("MDSTAT","")
if any(w in md.lower() for w in ("degraded","fail","recovery","resync","_")) and "[U" in md and "_" in md:
    alerts.append("posible RAID degradado (revisá mdstat)")
if e.get("FAILED_SYS"): alerts.append("unidades systemd (system) en fallo: "+e["FAILED_SYS"])
if e.get("FAILED_USR"): alerts.append("unidades systemd (user) en fallo: "+e["FAILED_USR"])
for b in backups:
    if b["stale"]: alerts.append("backup '%s' stale/desconocido (edad_h=%s) — raid0 sin cobertura fresca" % (b["servicio"],b["edad_h"]))
try:
    if int(e.get("MEM_USED_PCT","0"))>=92: alerts.append("memoria alta: "+e["MEM_USED_PCT"]+"%")
except: pass
doc={
 "ts": e["NOW_ISO"], "ts_epoch": int(e["NOW"]),
 "host": "kratos", "fuente": "host-vitals.sh (read-only, no-root)",
 "uptime": e.get("UPTIME"), "load": e.get("LOAD"), "cores": e.get("CORES"),
 "mem": {"used_pct": e.get("MEM_USED_PCT"), "total_gb": e.get("MEM_TOT_GB")},
 "cpu_temp": e.get("CPUTEMP"),
 "gpus": gpus(e.get("GPUS","")),
 "raid_mdstat": lines(e.get("MDSTAT","")),
 "disks_df": lines(e.get("DF","")),
 "smart": e.get("SMART"), "smart_note": e.get("SMART_NOTE",""),
 "updates_pendientes": e.get("UPDATES"),
 "systemd_failed": {"system": e.get("FAILED_SYS",""), "user": e.get("FAILED_USR","")},
 "docker": e.get("DOCKER"),
 "backups": backup_block,
 "git_riesgo": git_block,
 "alertas": alerts,
}
print(json.dumps(doc, ensure_ascii=False, indent=2))
PY
echo "[host-vitals] escrito $OUT"
python3 -c "import json;d=json.load(open('$OUT'));print('load',d['load'],'| mem',d['mem']['used_pct']+'%','| updates',d['updates_pendientes'],'| alertas',len(d['alertas']));[print('  ⚠',a) for a in d['alertas']]"
