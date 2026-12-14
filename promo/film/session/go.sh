#!/bin/sh
# go.sh LANG — fresh server + fresh client process, then one full capture run (resets the tee and the LANG folder)
cd "$(dirname "$0")"; L=${1:-en}
rm -rf $L tee; mkdir -p tee
client/killapp.sh; sleep 1
srv/run_server.sh >/dev/null 2>&1; sleep 1
pgrep -f 'Xvfb :99 ' >/dev/null || (setsid nohup Xvfb :99 -screen 0 3840x2160x24 -nolisten tcp > client/xvfb-99.log 2>&1 &); sleep 1
sh client/xapp.sh desk 2 99
for i in $(seq 1 60); do grep -q "WebSocket authenticated" srv/server.log && break; sleep 0.5; done
sleep 3
export CC_PATH=${CC_PATH:-/workspace/tools/npm/bin}   # Claude Code 2.1.337 (current); CC_PATH=/workspace/tools/npm-cc306/bin for 2.1.306
setsid nohup python3 capture_main.py $L > ${L}_capture.log 2>&1 &
