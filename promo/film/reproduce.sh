#!/bin/sh
# Rebuild every cut from committed inputs.   sh reproduce.sh      LANGS="zh" sh reproduce.sh      RE3D=1 sh reproduce.sh
# Inputs that must be committed on the delivery branch: film/ (comp, o3d, mspring, brand/, data/, footage/, frames/), the
# captures under session/, the scripts, requirements.txt. Audio is seeded; frames that already exist are skipped.
set -e
cd "$(dirname "$0")"
sh setup.sh
(python3 -m http.server 8777 --directory film >film-http.log 2>&1 &)
sleep 1
if [ "${RE3D:-0}" = 1 ]; then
  rm -rf film/frames/open film/frames/end
  python3 r3d_seq.py open 6.0 film/frames/open --sub 3
  python3 r3d_seq.py end 3.3 film/frames/end --sub 3 --handoff "comp.html"
fi
for L in ${LANGS:-en zh}; do
  python3 scripts/dump_events.py --comp "comp.html?lang=$L" --out "audio/events_$L.json"
  python3 music.py --events "audio/events_$L.json"            # the score follows the cut's own events (same BPM grid)
  python3 sound.py --events "audio/events_$L.json" --music audio/music.wav --out "audio/mix_$L.wav"
  N=$(python3 -c "import json,math;print(math.floor(json.load(open('audio/events_$L.json'))['meta']['dur']*30))")
  while [ "$(ls "film/out/frames_$L" 2>/dev/null | grep -c '^[0-9]*\.jpg$')" -lt "$N" ]; do   # resumable, time-boxed chunks
    python3 render_film.py --comp "comp.html?lang=$L" --out "film/out/frames_$L" --workers 2 --max-seconds 1100
  done
  ./encode.sh "film/out/frames_$L" "audio/mix_$L.wav" "deliver/openhuman-launch-$L.mp4"
done
