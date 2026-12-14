#!/bin/sh
for p in $(pgrep -f "bundle/openhuman_clien[t]"); do kill $p; done
