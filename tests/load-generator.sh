#!/bin/bash
# CPU load generator for Auto Scaling tests (run on EC2 via SSM Run Command).
# Usage: bash load-generator.sh start | stop
set -uo pipefail

case "${1:-}" in
  start)
    for _ in $(seq 1 "$(nproc)"); do
      nohup bash -c 'while :; do :; done' >/dev/null 2>&1 &
    done
    echo "Started $(nproc) CPU burner(s)"
    ;;
  stop)
    pkill -f 'while :; do :; done' >/dev/null 2>&1 || true
    echo "Stopped CPU burners"
    ;;
  *)
    echo "Usage: bash load-generator.sh start|stop" >&2
    exit 2
    ;;
esac
