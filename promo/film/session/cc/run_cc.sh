#!/bin/sh
# Claude Code as Leo's tool, pointed at the local OpenHuman server (through the byte tee on :18081). No Anthropic key exists here.
D=$(cd "$(dirname "$0")" && pwd)
export HOME=$D/home PATH=${CC_PATH:-/workspace/tools/npm-cc306/bin}:$PATH   # Claude Code 2.1.306: the version OpenHuman was measured against (docs/round3-plan.md, rooms/segmenter.rs)
export ANTHROPIC_BASE_URL=http://127.0.0.1:18081 ANTHROPIC_API_KEY=$(cat $D/leo.key)
export ANTHROPIC_MODEL=openhuman-human ANTHROPIC_SMALL_FAST_MODEL=openhuman-human
export CLAUDE_CODE_MAX_CONTEXT_TOKENS=1000000   # from the seat's exports (复制环境变量) since BUG-07
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
export DISABLE_NON_ESSENTIAL_MODEL_CALLS=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_TELEMETRY=1 DISABLE_AUTOUPDATER=1 DISABLE_ERROR_REPORTING=1
cd $D/work/api-design && exec claude --model openhuman-human --permission-mode default ${CC_EXTRA:-}
