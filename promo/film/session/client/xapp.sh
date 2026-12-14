#!/bin/sh
# Start a virtual X display and the REAL OpenHuman Linux desktop client (client/build/linux/.../openhuman_client) as Alice.
#   sh xapp.sh NAME SCALE       → DISPLAY :9N, HOME=session/client/home-NAME
D=$(cd "$(dirname "$0")" && pwd); NAME=${1:-desk}; SC=${2:-2}; N=${3:-99}
export DISPLAY=:$N
pgrep -f "Xvfb :$N " >/dev/null || (setsid nohup Xvfb :$N -screen 0 3840x2160x24 -nolisten tcp > $D/xvfb-$N.log 2>&1 &)
sleep 1
mkdir -p $D/home-$NAME
NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost HOME=$D/home-$NAME GDK_SCALE=$SC GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1 \
  setsid nohup env -u http_proxy -u HTTP_PROXY -u https_proxy -u HTTPS_PROXY -u all_proxy -u ALL_PROXY dbus-run-session -- /workspace/repos/openhuman/client/build/linux/arm64/release/bundle/openhuman_client > $D/app-$NAME.log 2>&1 &
