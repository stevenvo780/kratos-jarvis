#!/usr/bin/env bash
# stress-test.sh — suite de RESILIENCIA segura ("a ver si lo tumbo", pedido de Steven).
# Mete a los scripts del Consigliere en condiciones adversas (deps caídas, archivos faltantes,
# sensores congelados) y verifica que DEGRADEN CON GRACIA, no que crasheen. Audita la resiliencia
# de claw (fallback chain + watchdogs) READ-ONLY. NUNCA rompe claw: lo prueba alrededor, no lo tumba.
# Toda salida de test va a /tmp (no toca estado prod). Reusable: corré cuando quieras.
set -uo pipefail
V=/datos/claw-voice; MEM=/datos/claw-config/clawd/memory; CFG=/datos/claw-config/.openclaw/openclaw.json
g=$'\e[32m'; r=$'\e[31m'; y=$'\e[33m'; z=$'\e[0m'; pass=0; fail=0
ok(){ echo "${g}PASS${z} $1"; pass=$((pass+1)); }
no(){ echo "${r}FAIL${z} $1"; fail=$((fail+1)); }
echo "═══ STRESS-TEST de resiliencia · $(TZ=America/Bogota date '+%H:%M') ═══"

# Estado de claw ANTES (para probar que el suite no lo tumba)
claw_r0=$(docker inspect claw --format '{{.RestartCount}}' 2>/dev/null||echo -1)
claw_h0=$(curl -s -m4 http://127.0.0.1:18789/health 2>/dev/null|grep -c live)

echo "── 1. prefilter con OLLAMA caído (debe degradar a default, no crashear) ──"
out=$(OLLAMA_URL=http://127.0.0.1:59999 LIMIT=3 PREFILTER_OUT=/tmp/st-pf.json $V/decision-prefilter.sh 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -f /tmp/st-pf.json ]; then ok "prefilter degradó sin crash (rc=0, salida generada)"; else no "prefilter crasheó (rc=$rc)"; fi

echo "── 2. consigliere-delta con host-vitals FALTANTE (debe error limpio, no traceback) ──"
out=$(HOST_VITALS=/tmp/no-existe-$$.json $V/consigliere-delta.sh --peek 2>&1); rc=$?
if echo "$out"|grep -qi 'sin host-vitals'||[ $rc -eq 2 ]; then
  if echo "$out"|grep -qi 'Traceback'; then no "delta tiró traceback (no graceful)"; else ok "delta error limpio (rc=$rc)"; fi
else no "delta no manejó archivo faltante (rc=$rc)"; fi

echo "── 3. focus-gate con attention-state FALTANTE (debe ir UNKNOWN/conservador) ──"
out=$(ATTN_STATE=/tmp/no-existe-$$.json FOCUS_LEDGER=/tmp/st-gate.jsonl $V/focus-gate.sh --type test --text "decisión x" --prio normal 2>&1); rc=$?
if echo "$out"|grep -qiE 'DIFIERE|AGRUPA|PASA'; then ok "gate decidió bajo sensor ausente (conservador)"; else no "gate falló sin attention-state (rc=$rc)"; fi

echo "── 4. liveness: TRANSICIÓN sano→ciego debe gritar sensor_ciego (no callar) ──"
# baseline con vitals FRESCO (sano), luego vitals CONGELADO → la transición debe disparar
python3 -c "import json,time;n=int(time.time());json.dump({'ts_epoch':n,'alertas':[],'git_riesgo':{},'backups':{'servicios':[]}},open('/tmp/st-fresh.json','w'));json.dump({'ts_epoch':n-5000,'alertas':[],'git_riesgo':{},'backups':{'servicios':[]}},open('/tmp/st-frozen.json','w'))" 2>/dev/null
HOST_VITALS=/tmp/st-fresh.json ATTN_STATE=/tmp/st-fresh.json DELTA_STATE=/tmp/st-dstate.json $V/consigliere-delta.sh >/dev/null 2>&1  # baseline SANO
out=$(HOST_VITALS=/tmp/st-frozen.json ATTN_STATE=/tmp/st-frozen.json DELTA_STATE=/tmp/st-dstate.json STALE_S=1800 $V/consigliere-delta.sh --peek 2>&1)
if echo "$out"|grep -qi 'sensor_ciego'; then ok "sensor_ciego disparó en la transición sano→ciego"; else no "el sistema CALLÓ al quedar ciego (falso negativo)"; fi
# nota: tras disparar una vez hace dedup (novedad), pero loop-liveness.timer externo reporta la ceguera persistente cada 5min

echo "── 5. AUDIT fallback chain de claw (read-only) ──"
chain=$(grep -oiE 'claude-opus-4-8|claude-sonnet|claude-haiku|qwen3' "$CFG" 2>/dev/null|tr 'A-Z' 'a-z'|sort -u|tr '\n' ' ')
n=$(echo $chain|wc -w)
if [ "${n:-0}" -ge 3 ]; then ok "fallback chain con $n niveles: $chain"; else echo "${y}WARN${z} fallback chain con $n niveles: ${chain:-(no detectada)}"; fi

echo "── 6. AUDIT watchdogs/timers activos ──"
for t in claw-heal.timer claw-heartbeat.timer host-vitals.timer focus-guard-state.timer consigliere-pulse.timer loop-liveness.timer; do
  systemctl --user is-active "$t" >/dev/null 2>&1 && ok "timer $t activo" || no "timer $t INACTIVO"
done

echo "── 7. ¿el suite TUMBÓ a claw? (no debe) ──"
claw_r1=$(docker inspect claw --format '{{.RestartCount}}' 2>/dev/null||echo -1)
claw_h1=$(curl -s -m4 http://127.0.0.1:18789/health 2>/dev/null|grep -c live)
if [ "$claw_r0" = "$claw_r1" ] && [ "$claw_h1" = "1" ]; then ok "claw intacto (restarts $claw_r0→$claw_r1, vivo)"; else no "claw afectado (restarts $claw_r0→$claw_r1, vivo=$claw_h1)"; fi

rm -f /tmp/st-pf.json /tmp/st-gate.jsonl /tmp/st-frozen.json /tmp/st-fresh.json /tmp/st-dstate.json
echo "═══ RESULTADO: ${g}${pass} PASS${z} · $([ $fail -gt 0 ] && echo "${r}${fail} FAIL${z}" || echo "${fail} FAIL") ═══"
[ $fail -eq 0 ]
