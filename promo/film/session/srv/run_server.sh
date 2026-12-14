#!/bin/sh
# local OpenHuman server for the film's captures (memory backend, no external services)
cd "$(dirname "$0")"
/workspace/tools/bin/pk "release/openhuman-serve[r]"; /workspace/tools/bin/pk "teeprox[y].py"; sleep 0.5
OPENHUMAN_ACK_ONLINE=0 OPENHUMAN_BACKEND=memory OPENHUMAN_PORT=18080 OPENHUMAN_HOST=127.0.0.1 RUST_LOG=info \
  setsid nohup /workspace/tools/target/release/openhuman-server > server.log 2>&1 &
setsid nohup python3 ../teeproxy.py 18081 18080 ../tee > tee.log 2>&1 &
for i in $(seq 1 40); do curl -s -m 1 http://127.0.0.1:18080/health >/dev/null && break; sleep 0.25; done
curl -s http://127.0.0.1:18080/health; echo
