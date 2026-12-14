"""verify_capture.py LANG — checks one capture take: 3 message.received, aux title calls answered locally (JSON),
recording length == rec_stop-rec_start, curl stream ends data: [DONE]. Writes verify/capture_<LANG>.json."""
import json, os, re, subprocess, sys
L = sys.argv[1]; S = os.path.dirname(os.path.abspath(__file__)); D = f'{S}/{L}'
cl = open(f'{D}/client.log', encoding='utf-8', errors='replace').read()
sv = re.sub(r'\x1b\[[0-9;]*m', '', open(f'{D}/server.log', encoding='utf-8', errors='replace').read())
recv = re.findall(r'"event_type":"message.received"', cl)
aux = re.findall(r'Auxiliary request answered locally \(not delivered to the human\) answer=(.*)', sv)
ev = {e['kind']: e['t'] for e in json.load(open(f'{D}/timeline.json'))['events']}
dur = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f'{D}/client.mkv'], capture_output=True, text=True).stdout)
def isjson(a):
    m = re.match(r'Text\("(.*)"\)$', a.strip())
    try: json.loads(m.group(1).encode().decode('unicode_escape')); return True
    except Exception: return False
r = {'lang': L, 'message_received': len(recv), 'aux_answered_locally': aux, 'aux_all_json': all(isjson(a) for a in aux) and len(aux) == 2,
     'mkv_s': round(dur, 2), 'rec_span_s': round(ev['rec_stop'] - ev['rec_start'], 2),
     'sse_done': open(f'{D}/sam_sse.txt').read().rstrip().endswith('data: [DONE]')}
# every answer Alice typed must reach its caller whole (xdotool once dropped the last keys of a reply: "Approv")
sys.path.insert(0, S); TX = {}
exec(re.search(r"^TEXT = \{.*?^\}\[LANG\]", open(f'{S}/capture_main.py', encoding='utf-8').read(), re.S | re.M).group(0).replace('[LANG]', ''), {}, TX)
def streamed(f):
    raw = open(f, 'rb').read().decode('utf-8', 'replace')
    return ''.join(json.loads('"' + m + '"') for m in re.findall(r'"(?:text|delta|content)":"((?:[^"\\]|\\.)*)"', raw))
outs = [streamed(f'{D}/tee/{f}') for f in sorted(os.listdir(f'{D}/tee')) if f.endswith('resp.bin')]
r['replies_whole'] = {k: any(TX['TEXT'][L][k] in o for o in outs) for k in ('alice', 'alice_mia', 'alice_sam')}
r['ok'] = all(r['replies_whole'].values()) and r['message_received'] == 3 and r['aux_all_json'] and abs(r['mkv_s'] - r['rec_span_s']) < 0.3 and r['sse_done']
os.makedirs(f'{S}/verify', exist_ok=True); json.dump(r, open(f'{S}/verify/capture_{L}.json', 'w'), indent=1, ensure_ascii=False)
print(json.dumps(r, ensure_ascii=False))
