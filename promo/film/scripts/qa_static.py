"""qa_static.py MEDIA [--px 60] [--min 1.0] — frame-difference pass on a rendered film.
Decodes the picture at 960x540 grey, counts the pixels that change by more than 12/255 between consecutive frames and
lists every stretch where the picture is effectively static (fewer than --px changed pixels: at most a caret blink)
for longer than --min seconds. Typing, a spinner or a moving camera all count as motion.
Media may be an MP4 or a directory of %05d.jpg frames."""
import argparse, os, subprocess, sys
import numpy as np
ap = argparse.ArgumentParser(); ap.add_argument('media'); ap.add_argument('--min', type=float, default=1.0); ap.add_argument('--fps', type=int, default=30)
ap.add_argument('--px', type=int, default=60, help='a frame is static when fewer than this many pixels (of 960x540) change by > 12/255')
a = ap.parse_args()
W, H = 960, 540
if os.path.isdir(a.media):
    src = ['-framerate', str(a.fps), '-i', os.path.join(a.media, '%05d.jpg')]
else:
    src = ['-i', a.media]
raw = subprocess.run(['ffmpeg', '-v', 'error', *src, '-vf', f'scale={W}:{H}:flags=area,format=gray', '-f', 'rawvideo', '-'],
                     capture_output=True, check=True).stdout
fr = np.frombuffer(raw, np.uint8).reshape(-1, H, W).astype(np.int16)
d = np.array([(np.abs(fr[i + 1] - fr[i]) > 12).sum() for i in range(len(fr) - 1)], float)   # changed pixels i → i+1
runs, s = [], None
for i, v in enumerate(list(d) + [1e9]):
    if v < a.px and s is None: s = i
    elif v >= a.px and s is not None:
        if (i - s + 1) / a.fps > a.min: runs.append((s, i))
        s = None
print(f'# qa_static {a.media}: {len(fr)} frames at 960x540 grey; static = fewer than {a.px} px change by >12/255 frame to frame; runs > {a.min:.1f} s')
for s, e in runs:
    print(f'static {s / a.fps:6.2f}–{e / a.fps:6.2f} s  ({(e - s + 1) / a.fps:.2f} s, max {int(d[s:e].max())} px changed)')
if not runs: print('no static stretch')
