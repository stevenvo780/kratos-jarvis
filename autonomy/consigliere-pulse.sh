#!/usr/bin/env bash
# consigliere-pulse.sh — pipeline SHADOW end-to-end del Consigliere.
# Cablea las 4 piezas:  host-vitals (verdad de infra)  →  consigliere-delta (NOVEDAD)
#   →  focus-gate (decide PASA/DIFIERE/AGRUPA según el estado de atención de Steven)
#   →  ledger shadow de lo que NOTIFICARÍA.  En shadow NO envía nada: solo recomienda y loguea.
# Es la demostración del Consigliere como SISTEMA. On-demand, no martillea (lee archivos ya
# refrescados por el timer; una sola pasada).  Env de test: HOST_VITALS, DELTA_STATE.
set -uo pipefail
HV="${HOST_VITALS:-/datos/claw-config/clawd/memory/host-vitals.json}"
DELTA="/datos/claw-voice/consigliere-delta.sh"
GATE="/datos/claw-voice/focus-gate.sh"
LEDGER="${PULSE_LEDGER:-/datos/claw-config/clawd/memory/consigliere-pulse-shadow.jsonl}"
now_iso=$(date -Is)

# 1) NOVEDAD (consume: avanza el baseline; exit 10 = sin novedad)
delta_json="$(HOST_VITALS="$HV" "$DELTA" 2>/dev/null)"; drc=$?
if [ "$drc" -eq 10 ]; then
  echo "[pulse SHADOW] sin novedad — nada que decir. (el Consigliere calla cuando no cambió nada)"
  exit 0
fi

# 2) Por cada novedad → el gate decide según atención → registro integrado
python3 - "$delta_json" "$GATE" "$LEDGER" "$now_iso" <<'PY'
import sys, json, subprocess, os
delta = json.loads(sys.argv[1]); GATE, LEDGER, now = sys.argv[2], sys.argv[3], sys.argv[4]
# CALIBRACIÓN (aprendizaje): clases que Steven ignora/marca ruido → techo AGRUPA.
# Aprendizaje implícito (consigliere-impact) calibra infra:unpushed / infra:repos_sin_upstream.
CAL=os.path.join(os.path.dirname(LEDGER),"consigliere-calibration.json")
try: calib=json.load(open(CAL,encoding="utf-8")).get("clases",{})
except Exception: calib={}
TIPO2CLASS={"unpushed_sube":"infra:unpushed","nuevo_solo_local":"infra:repos_sin_upstream"}
records, summ = [], {"PASA":0,"DIFIERE":0,"AGRUPA":0}
for n in delta.get("novedades", []):
    prio = n.get("prio","normal")
    klass = TIPO2CLASS.get(n.get("tipo",""))
    calib_capped = bool(klass and (calib.get(klass,{}) or {}).get("cap")=="AGRUPA")
    if calib_capped: prio = "low"   # Steven ya mostró que esto no lo mueve → no insistir
    r = subprocess.run([GATE,"--type",f"infra:{n.get('tipo','')}","--text",n.get("txt",""),
                        "--prio",prio], capture_output=True, text=True)
    try: dec = json.loads(r.stdout.strip().splitlines()[-1])
    except Exception: dec = {"accion":"DIFIERE","por_que":"gate sin salida parseable"}
    acc = dec.get("accion","DIFIERE"); summ[acc] = summ.get(acc,0)+1
    records.append({"novedad":n, "decision":dec, "calib_capped":calib_capped})
out = {"ts":now,"mode":"shadow","resumen":summ,"items":records,
       "notificaria_ahora":[x for x in records if x["decision"].get("accion")=="PASA"]}
with open(LEDGER,"a",encoding="utf-8") as f: f.write(json.dumps(out,ensure_ascii=False)+"\n")
# salida humana
print(f"[pulse SHADOW] {len(records)} novedad(es) → PASA={summ['PASA']} DIFIERE={summ['DIFIERE']} AGRUPA={summ['AGRUPA']}")
for x in records:
    n,d = x["novedad"], x["decision"]
    print(f"  · [{d.get('accion')}] ({n.get('prio')}) {n.get('txt')}  — {d.get('por_que','')}")
if out["notificaria_ahora"]:
    print(f"  → NOTIFICARÍA ahora (en shadow no se envía): {len(out['notificaria_ahora'])} item(s)")
PY
