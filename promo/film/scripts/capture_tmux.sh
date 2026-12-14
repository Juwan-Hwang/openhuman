#!/bin/sh
# capture_tmux.sh SESSION OUTDIR [COLS ROWS INTERVAL]
# Record a REAL terminal app (Claude Code, a TUI, a REPL) as coloured snapshots: a fixed-size tmux pane is captured with
# `capture-pane -e -p` (keeps SGR colours) every INTERVAL seconds into OUTDIR/00000.ans …, plus a .times file.
# Drive the session yourself (`tmux send-keys -t SESSION 'text' Enter`) or let a human/agent type into it.
# Then: python3 scripts/ansi2json.py film/data/term.json idle=OUTDIR/00012.ans done=OUTDIR/00090.ans
#   tmux new-session -d -s cc -x 110 -y 30 'claude --model anything'     # start the app at the film's pane size
#   sh scripts/capture_tmux.sh cc session/cc/snaps 110 30 0.2 &
# Stop with Ctrl-C (or kill). MASK SECRETS before committing: python3 scripts/scan_secrets.py --fix session/
set -e
S=${1:?tmux session}; OUT=${2:?outdir}; COLS=${3:-110}; ROWS=${4:-30}; DT=${5:-0.2}
mkdir -p "$OUT"
tmux resize-window -t "$S" -x "$COLS" -y "$ROWS" 2>/dev/null || true
i=0
while tmux has-session -t "$S" 2>/dev/null; do
  f=$(printf '%s/%05d.ans' "$OUT" "$i")
  tmux capture-pane -t "$S" -e -p > "$f"
  date +%s.%N >> "$OUT/.times"
  i=$((i+1)); sleep "$DT"
done
echo "captured $i snapshots → $OUT"
