#!/usr/bin/env bash
# Dead-man's-switch (lado kratos): escribe un latido a la NAS SOLO si claw está sano.
# Si claw o kratos caen, el latido se enfría y la NAS alerta a Steven (watcher externo).
set -uo pipefail
KEY="${KEY:-/home/USER/.ssh/nas-backup-key}"
NAS="${NAS:-nas@192.168.78.144}"
HB="${HB:-/mnt/pool/backups/claw-heartbeat.txt}"
h="$(curl -s -m 6 http://127.0.0.1:18789/health 2>/dev/null)"
if echo "$h" | grep -q '"ok":true'; then
  ts="$(date +%s)"
  ssh -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 "$NAS" "printf '%s OK\n' '$ts' > '$HB'" 2>/dev/null
fi
