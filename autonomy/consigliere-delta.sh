#!/usr/bin/env bash
# consigliere-delta.sh — motor de NOVEDAD del Consigliere (limitación #3 de Jarvis).
# Lee host-vitals.json (dato vivo), lo compara contra el último estado YA surfaced y
# emite SOLO el delta: lo nuevo, lo que empeoró, lo que se resolvió. Núcleo de
# "cada notificación debe tener valor": sin delta => no hay nada que decir.
#
# v2 (review de Jarvis): LIVENESS como novedad de primera clase. Si un timer muere,
# host-vitals/attention-state se congelan → "sin cambios" sería un FALSO NEGATIVO
# (sensor muerto == sistema en calma). Por eso chequea frescura contra el reloj REAL
# y emite `sensor_ciego` si un sensor pasó su 2×intervalo (>30min). El consigliere
# NO puede callar por estar ciego. Prioridades alineadas a la matriz infra→gate de Jarvis.
# Read-only sobre los vitals; el único archivo que escribe es su propio snapshot.
#
# Uso: consigliere-delta.sh [--peek]   (--peek = no consume baseline)
# Exit 0 con novedad, 10 sin novedad.
set -uo pipefail
VITALS="${HOST_VITALS:-/datos/claw-config/clawd/memory/host-vitals.json}"
ATTN="${ATTN_STATE:-/datos/claw-config/clawd/memory/attention-state.json}"
STATE="${DELTA_STATE:-/datos/claw-config/clawd/memory/consigliere-last-surfaced.json}"
STALE_S="${STALE_S:-1800}"   # 2× el intervalo de 15min
PEEK=0; [ "${1:-}" = "--peek" ] && PEEK=1
NOW="$(date +%s)"
[ -f "$VITALS" ] || { echo '{"error":"sin host-vitals.json"}'; exit 2; }

python3 - "$VITALS" "$ATTN" "$STATE" "$PEEK" "$NOW" "$STALE_S" <<'PY'
import sys, json, os
vitals_p, attn_p, state_p, peek, now, stale_s = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]=="1", int(sys.argv[5]), int(sys.argv[6])
V = json.load(open(vitals_p, encoding="utf-8"))
S = {}
if os.path.exists(state_p):
    try: S = json.load(open(state_p, encoding="utf-8"))
    except Exception: S = {}

# --- LIVENESS: ¿algún sensor quedó ciego (congelado)? contra reloj REAL ---
def age_of(path, default=10**9):
    try: return now - int(json.load(open(path, encoding="utf-8")).get("ts_epoch", 0))
    except Exception: return default
ciegos = []
if age_of(vitals_p) > stale_s: ciegos.append("host-vitals")
if (not os.path.exists(attn_p)) or age_of(attn_p) > stale_s: ciegos.append("attention-state")

# --- señales que nos importan (proyección estable de los vitals) ---
def sig(v):
    g = v.get("git_riesgo", {}) or {}
    bks = {b["servicio"]: bool(b.get("stale")) for b in (v.get("backups", {}).get("servicios", []) or [])}
    return {
        "alertas": sorted(v.get("alertas", []) or []),
        "unpushed_total": g.get("commits_sin_pushear_total", 0),
        "repos_sin_upstream": g.get("repos_sin_upstream", 0),
        "backups_stale": bks,
        "ciegos": sorted(ciegos),
    }
cur, prev = sig(V), S.get("sig", {})
nov = []

# liveness primero (lo más importante: el consigliere no puede callar por estar ciego)
cc, pc = set(cur["ciegos"]), set(prev.get("ciegos", []))
for s in sorted(cc - pc): nov.append({"tipo":"sensor_ciego","prio":"high","txt":f"sensor '{s}' congelado >{stale_s//60}min — el Consigliere está parcialmente CIEGO; su silencio no es señal de calma"})
for s in sorted(pc - cc): nov.append({"tipo":"sensor_ok","prio":"low","txt":f"sensor '{s}' volvió a refrescar"})

# alertas nuevas / resueltas (raid → critical: única infra que rompe FLOW)
ca, pa = set(cur["alertas"]), set(prev.get("alertas", []))
for a in sorted(ca - pa):
    crit = any(w in a.lower() for w in ("raid","degrad","disco","disk fail"))
    nov.append({"tipo":"alerta_nueva","prio":"critical" if crit else "high","txt":a})
for a in sorted(pa - ca): nov.append({"tipo":"alerta_resuelta","prio":"low","txt":"se resolvió: "+a})

# backups stale / recuperados
for svc, st in cur["backups_stale"].items():
    was = prev.get("backups_stale", {}).get(svc)
    if st and not was: nov.append({"tipo":"backup_stale","prio":"high","txt":f"backup '{svc}' quedó stale — raid0 sin cobertura fresca"})
    if was and not st: nov.append({"tipo":"backup_ok","prio":"low","txt":f"backup '{svc}' volvió a estar fresco"})

# git (solo cambios significativos; siempre AGRUPA via prio low)
du = cur["unpushed_total"] - prev.get("unpushed_total", cur["unpushed_total"])
if prev and du >= 3: nov.append({"tipo":"unpushed_sube","prio":"low","txt":f"+{du} commits sin pushear (total {cur['unpushed_total']})"})
dnu = cur["repos_sin_upstream"] - prev.get("repos_sin_upstream", cur["repos_sin_upstream"])
if prev and dnu >= 1: nov.append({"tipo":"nuevo_solo_local","prio":"low","txt":f"+{dnu} repos solo-local (total {cur['repos_sin_upstream']})"})

# severidad compuesta (Jarvis): raid ∧ backup_stale = doomsday → una sola escalación
raid_now = any("raid" in a.lower() or "degrad" in a.lower() for a in cur["alertas"])
bk_stale_now = any(cur["backups_stale"].values())
if raid_now and bk_stale_now:
    nov = [n for n in nov if n["tipo"] not in ("alerta_nueva","backup_stale")]
    nov.insert(0, {"tipo":"doomsday","prio":"critical","txt":"AMBAS capas caídas: RAID0 sin redundancia Y backup sin cobertura fresca — congelá escrituras y respaldá ya"})

out = {"hay_novedad": bool(nov), "novedades": nov, "ts": V.get("ts"),
       "ciegos": cur["ciegos"], "baseline_existia": bool(prev)}
print(json.dumps(out, ensure_ascii=False, indent=2))

if not peek:
    json.dump({"sig": cur, "ts": V.get("ts")}, open(state_p, "w", encoding="utf-8"), ensure_ascii=False, indent=2)

sys.exit(0 if nov else 10)
PY
