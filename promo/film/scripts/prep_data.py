"""prep_data.py LANG — turn one real capture session (session/<LANG>/) into the comp's data (film/data/<LANG>/).

  cc.json    Claude Code pane: every distinct tmux snapshot as styled rows, with its capture time (s since capture start)
  cx.json    Codex pane, same
  wall.json  the REAL request body Claude Code sent for Leo's one sentence (tee 0002: POST /v1/messages), as bytes →
             text, its byte length, and where the sentence sits in it (the dive)
  sse.json   curl's REAL server-sent events for Sam's request (sam_sse.txt): every `data:` line, ending `data: [DONE]`
  seen.json  what Alice's client actually received for each message (message.received text, from the client's own log)
  timeline.json  the capture's event times (copied)
  footage/client/%04d.webp  Alice's Linux client (client.mkv) at 15 fps, 1584 px wide; footage/web/%04d.webp the web build
Nothing is retyped: every string comes from a capture file. Keys are masked by scan_secrets.py before commit.
"""
import json, os, re, subprocess, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from ansi2json import parse  # noqa: E402

L = sys.argv[1] if len(sys.argv) > 1 else 'en'
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = f'{ROOT}/session/{L}'
D = f'{ROOT}/film/data/{L}'
os.makedirs(D, exist_ok=True)
tl = json.load(open(f'{S}/timeline.json'))
EV = {e['kind']: e['t'] for e in tl['events']}


def snaps(name, t0, t1):
    d = f'{S}/{name}_snaps'
    times = [float(x) for x in open(f'{d}/times.txt').read().split()]
    out, last = [], None
    for i, t in enumerate(times):
        if t < t0 or t > t1:
            continue
        raw = open(f'{d}/{i:05d}.ans', encoding='utf-8', errors='replace').read()
        if raw == last:
            continue
        last = raw
        rows = parse(raw)
        out.append({'t': round(t, 3), 'rows': rows[:24]})
    return out


cc = snaps('cc', EV['cc_type_start'] - 1.5, EV['cc_reply_shown'] + 3.0)
cx = snaps('cx', EV['cx_type_start'] - 1.5, EV['cx_reply_shown'] + 2.0)
json.dump(cc, open(f'{D}/cc.json', 'w'), ensure_ascii=False)
json.dump(cx, open(f'{D}/cx.json', 'w'), ensure_ascii=False)

# the request Claude Code sent for Leo's sentence (the biggest /v1/messages request in the tee)
# The dive shows the request Claude Code sent for Leo's sentence. One tee file is one TCP connection, and Claude Code keeps its connection alive: 0001-req.bin can hold the 4 KB title call
# AND the main request. Split it into requests by Content-Length (v3 had counted the title call + the second request's
# headers, x-api-key included, as part of the body). Header lines end in CRLF, or LF in tee files an older scan_secrets
# --fix rewrote in text mode; the JSON bodies hold no raw newlines, so they are byte-exact either way.
def requests_in(b):
    i = 0
    while i < len(b):
        ends = [e for e in (b.find(b'\r\n\r\n', i), b.find(b'\n\n', i)) if e >= 0]
        if not ends: return
        e = min(ends); sep = 4 if b[e:e + 4] == b'\r\n\r\n' else 2
        head = b[i:e].decode('latin-1'); m = re.search(r'(?im)^content-length:\s*(\d+)', head)
        n = int(m.group(1)) if m else len(b) - e - sep
        yield head.split(' ', 2)[:2], b[e + sep:e + sep + n]
        i = e + sep + n
best = None
for f in sorted(os.listdir(f'{S}/tee')):
    if not f.endswith('-req.bin'):
        continue
    for (meth, path), body in requests_in(open(f'{S}/tee/{f}', 'rb').read()):
        if meth != 'POST' or not path.startswith('/v1/messages'):
            continue
        try: msgs = json.loads(body).get('messages', [])
        except ValueError: continue
        # the request for Leo's sentence opens the turn: no assistant message yet (later ones carry the Bash tool_use and its
        # tool_result after Alice ran his tool, and are bigger)
        if any(m.get('role') == 'assistant' for m in msgs):
            continue
        if best is None or len(body) > len(best[1]):
            best = (f, body)
f, body = best
seen = []
for line in open(f'{S}/client.log', encoding='utf-8', errors='replace'):
    if '"event_type":"message.received"' in line:
        seen.append(json.loads(line[line.index('{'):])['data'].get('text'))
json.dump(seen, open(f'{D}/seen.json', 'w'), ensure_ascii=False)
sentence = seen[0]
text = body.decode('utf-8')
k = text.index(sentence)
json.dump({'file': f, 'bytes': len(body), 'chars': len(text), 'text': text, 'at': k, 'len': len(sentence),
           'sentence': sentence, 'sentence_bytes': len(sentence.encode())}, open(f'{D}/wall.json', 'w'), ensure_ascii=False)

sse = [l for l in open(f'{S}/sam_sse.txt', encoding='utf-8').read().split('\n') if l.startswith('data:')]
json.dump({'request': json.load(open(f'{S}/sam_request.json')), 'lines': sse}, open(f'{D}/sse.json', 'w'), ensure_ascii=False)
json.dump(tl, open(f'{D}/timeline.json', 'w'), ensure_ascii=False, indent=1)

# footage
fd = f'{D}/footage/client'
def stale(out, src):   # a new take must never reuse frames extracted from an older one
    return not os.path.exists(out) or os.path.getmtime(out) < os.path.getmtime(src)
if stale(f'{fd}/count.json', f'{S}/client.mkv'):
    import shutil; shutil.rmtree(fd, ignore_errors=True)
os.makedirs(fd, exist_ok=True)
if not os.path.exists(f'{fd}/count.json'):   # count.json is written only after a COMPLETE extraction (resumable runs)
    subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', f'{S}/client.mkv', '-vf', 'fps=15,scale=1584:-2:flags=lanczos',
                    '-c:v', 'libwebp', '-quality', '82', '-start_number', '0', f'{fd}/%04d.webp'], check=True)
wd = f'{D}/footage/web'
if os.path.exists(f'{S}/web/info.json') and stale(f'{wd}/info.json', f'{S}/web/info.json'):
    import shutil; shutil.rmtree(wd, ignore_errors=True)
os.makedirs(wd, exist_ok=True)
if os.path.exists(f'{S}/web/info.json'):
    info = json.load(open(f'{S}/web/info.json'))
    for i in range(len(info['times'])):
        if stale(f'{wd}/{i:04d}.webp', f'{S}/web/{i:04d}.png'):
            subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', f'{S}/web/{i:04d}.png', '-vf', 'scale=1584:-2:flags=lanczos',
                            '-c:v', 'libwebp', '-quality', '82', f'{wd}/{i:04d}.webp'], check=True)
    json.dump(info, open(f'{wd}/info.json', 'w'))
n = len([x for x in os.listdir(fd) if x.endswith('.webp')])
# where Alice's reply leaves the composer and lands as her bubble, measured on the footage itself (the client draws a
# second or more after the keystroke on software GL, so event time + a guessed lag is not good enough): first frame after
# her Ctrl+Enter whose composer band changes (send_frame) and whose sent-bubble band changes (sent_frame), 15 fps.
def _band(i, box):
    from PIL import Image
    import numpy as np
    im = Image.open(f'{fd}/{i:04d}.webp').convert('L'); W = im.width / 1584
    return np.asarray(im.crop(tuple(int(v * W) for v in box)), dtype=np.int16)
cnt = {'n': n}
try:
    import numpy as np
    s0 = int((EV['alice_send'] - EV['rec_start']) * 15)
    COMPOSER, BUBBLE = (396, 893, 1087, 932), (840, 774, 1130, 828)   # details pane open: her bubble sits at the chat column's right edge
    b0c, b0b = _band(s0, COMPOSER), _band(s0, BUBBLE)
    for i in range(s0 + 1, min(n, s0 + 75)):
        if 'send_frame' not in cnt and np.abs(_band(i, COMPOSER) - b0c).mean() > 2: cnt['send_frame'] = i
        if 'sent_frame' not in cnt and np.abs(_band(i, BUBBLE) - b0b).mean() > 2: cnt['sent_frame'] = i
        if 'send_frame' in cnt and 'sent_frame' in cnt: break
    # the composer also changes while her last keystrokes are still being drawn: send_frame is the first frame of the run
    # of frames, ending at sent_frame, whose composer already looks like it does once the bubble is drawn (cleared)
    if 'sent_frame' in cnt:
        cs = _band(cnt['sent_frame'], COMPOSER); j = cnt['sent_frame']
        while j - 1 > s0 and np.abs(_band(j - 1, COMPOSER) - cs).mean() <= 2: j -= 1
        cnt['send_frame'] = j
except Exception as e:  # noqa: BLE001
    print('send/sent frame not measured:', e)
# the tool beat, measured on the footage the same way (bands in 1584-px footage coordinates, details pane open):
#   form_frame   Leo's Bash form open and settled; cmd0 / cmd1 first and last frame her command changes in the field;
#   exec_frame   "结果 · 执行中" appears under 执行; result_frame the pane, scrolled to the result, settled
try:
    import numpy as np
    fe = lambda k: int((EV[k] - EV['rec_start']) * 15)
    PANE, FIELD_IN, EXECB = (1176, 80, 1584, 1008), (1225, 762, 1420, 778), (1211, 915, 1548, 1008)
    def diff(i, j, box): return float(np.abs(_band(i, box) - _band(j, box)).mean())
    def settle(i0, box, i1):
        # still for 14 frames (0.93 s): under load the client draws one wheel notch per ~10 frames, so a pause between
        # notches (9 still frames, EN v3 take) is not 'settled'
        for i in range(i0, min(i1, n - 15)):
            if all(diff(i + k, i + k + 1, box) < 0.3 for k in range(14)): return i
        return i0
    f0 = fe('alice_bash_open'); fA = fe('alice_cmd_type_start'); fX = fe('alice_exec')
    cnt['form_frame'] = settle(f0 + 3, PANE, fA + 30)
    # 执行 first: the band under the button changes ("结果 · 执行中"); the field's own focus ring also changes at that press,
    # so her typing is only looked for BEFORE it
    xf = next((i + 1 for i in range(fA, min(n - 1, fX + 60)) if diff(i, i + 1, EXECB) > 2), None)
    if xf: cnt['exec_frame'] = xf
    ch = [i for i in range(fA, min(n - 1, (xf or fX + 30) - 2)) if diff(i, i + 1, FIELD_IN) > 1.0]
    if ch: cnt['cmd0'], cnt['cmd1'] = ch[0] + 1, ch[-1] + 1
    # where her typed text ends in the field, per frame (footage x): the client's own orange caret if drawn, else the end of
    # the dark glyph run from the left (a gap > 8 px ends it: the rig's I-beam pointer sits further right). The comp's dot
    # rides just after it, so it never covers a character the client has already drawn.
    def text_end(i):
        from PIL import Image
        a = np.asarray(Image.open(f'{fd}/{i:04d}.webp').convert('RGB').crop((1222, 760, 1440, 780)), dtype=np.int16)
        dark = (a.mean(2) < 150).any(0); orange = ((a[:, :, 0] - a[:, :, 2]) > 60).any(0)
        if orange.any(): return 1222 + int(np.nonzero(orange)[0].max())
        end, gap = None, 0
        for c in range(5, len(dark)):
            if dark[c]: end, gap = c, 0
            elif end is not None:
                gap += 1
                if gap > 8: break
        return 1222 + (end if end is not None else 6)
    if 'cmd0' in cnt:
        cnt['field_end'] = {str(i): text_end(i) for i in range(max(0, cnt['cmd0'] - 4), min(n, cnt.get('exec_frame', cnt['cmd1'] + 10) + 3))}
    r0 = fe('alice_result_scroll')
    moved = next((i for i in range(r0, min(n, r0 + 45)) if diff(i, r0, PANE) > 2), r0)
    cnt['result_frame'] = settle(moved, PANE, moved + 60)
except Exception as e:  # noqa: BLE001
    print('tool frames not measured:', e)
json.dump(cnt, open(f'{fd}/count.json', 'w'))
print(f'{L}: cc {len(cc)} snaps, cx {len(cx)} snaps, request {len(body)} B ({f}), sentence at char {k}, '
      f'seen {len(seen)}, sse {len(sse)} lines, client frames {n}')
