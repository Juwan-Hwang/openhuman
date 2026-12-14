"""asciinema v2 .cast (or `script -T` style recordings converted to .cast) → styled snapshots at chosen times, same JSON
schema as ansi2json.py, using the pyte terminal emulator (pip install pyte).

  python3 scripts/cast2json.py session/seat.cast film/data/seat.json --times 1.0 2.5 4.0 [--size 100x28]
Each output key is "t=<seconds>"; rows are lists of spans {t, fg, bg, b, i, inv}.
"""
import argparse, json
import pyte

PAL = {'black': '#000000', 'red': '#cd3131', 'green': '#0dbc79', 'brown': '#e5e510', 'yellow': '#e5e510', 'blue': '#2472c8', 'magenta': '#bc3fbc',
       'cyan': '#11a8cd', 'white': '#e5e5e5', 'brightblack': '#666666', 'brightred': '#f14c4c', 'brightgreen': '#23d18b', 'brightyellow': '#f5f543',
       'brightblue': '#3b8eea', 'brightmagenta': '#d670d6', 'brightcyan': '#29b8db', 'brightwhite': '#ffffff'}


def col(c):
    if c in (None, 'default'): return None
    if c in PAL: return PAL[c]
    return '#' + c if len(c) == 6 and all(ch in '0123456789abcdefABCDEF' for ch in c) else None


def snap(screen):
    rows = []
    for y in range(screen.lines):
        line = screen.buffer[y]; spans = []; cur = None
        for x in range(screen.columns):
            ch = line[x]; st = {'fg': col(ch.fg), 'bg': col(ch.bg), 'b': int(ch.bold), 'i': int(ch.italics), 'inv': int(ch.reverse)}
            if cur and all(cur[k] == st[k] for k in st): cur['t'] += ch.data
            else: cur = {'t': ch.data, **st}; spans.append(cur)
        while spans and not spans[-1]['t'].strip() and not spans[-1]['bg']: spans.pop()
        if spans: spans[-1]['t'] = spans[-1]['t'].rstrip() if not spans[-1]['bg'] else spans[-1]['t']
        rows.append(spans)
    return rows


ap = argparse.ArgumentParser(); ap.add_argument('cast'); ap.add_argument('out'); ap.add_argument('--times', type=float, nargs='+', required=True); ap.add_argument('--size', default=None)
a = ap.parse_args()
lines = open(a.cast, encoding='utf-8').read().splitlines(); head = json.loads(lines[0])
cols, rows_ = (map(int, a.size.split('x')) if a.size else (head.get('width', 100), head.get('height', 28)))
screen = pyte.Screen(cols, rows_); stream = pyte.Stream(screen)
events = [json.loads(l) for l in lines[1:] if l.strip()]
out = {}; times = sorted(a.times); k = 0
for t, kind, data in events:
    while k < len(times) and t > times[k]: out[f't={times[k]}'] = snap(screen); k += 1
    if kind == 'o': stream.feed(data)
while k < len(times): out[f't={times[k]}'] = snap(screen); k += 1
json.dump(out, open(a.out, 'w'), ensure_ascii=False)
for name, rows in out.items():
    print('==', name)
    for j, r in enumerate(rows):
        s = ''.join(x['t'] for x in r)
        if s.strip(): print(j, s[:100])
