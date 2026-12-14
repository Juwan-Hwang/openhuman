#!/bin/sh
# OpenAI Codex CLI as Mia's tool, pointed at the local OpenHuman server (through the byte tee on :18081). No OpenAI key exists here.
D=$(cd "$(dirname "$0")" && pwd)
export CODEX_HOME=$D/home PATH=/workspace/tools/npm/bin:$PATH OPENHUMAN_KEY=$(cat $D/mia.key)
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
# Codex 0.17x keeps an app-server daemon alive after the TUI exits, holding the env (and key) it started with: stop it first
/workspace/tools/bin/pk "app-server-daemo[n]"; sleep 0.3
cd $D/work/web && exec codex
