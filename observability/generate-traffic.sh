#!/usr/bin/env bash
# Uso: ./generate-traffic.sh http://<alb_dns_name> [ok|notfound] [N]
# ok       -> GET /rest/health (200)
# notfound -> GET a short URL inexistente (404, no cuenta contra el SLO)
set -euo pipefail
BASE="${1:?Uso: $0 http://<alb_dns_name> [ok|notfound] [N]}"
MODE="${2:-ok}"
N="${3:-200}"

case "$MODE" in
  ok)       PATH_REQ="/rest/health" ;;
  notfound) PATH_REQ="/no-existe-$(date +%s)" ;;
  *) echo "modo invalido: $MODE" >&2; exit 1 ;;
esac

for i in $(seq 1 "$N"); do
  curl -s -o /dev/null -w "%{http_code}\n" "${BASE}${PATH_REQ}"
  sleep 0.2
done | sort | uniq -c
