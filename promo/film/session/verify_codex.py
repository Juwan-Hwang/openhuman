"""verify_codex.py — does Codex (wire_api=responses) send side calls, and do they stay away from Alice? (BUG-03, Codex part)

Mia writes one sentence from the real Codex CLI; we record every request Codex makes (byte tee), what the server did with
each (server.log), and what reached Alice's real client (app log). Alice answers through the composer; the answer must
stream back into Codex. Evidence: session/verify/codex/.
"""
import json, os, re, subprocess, time

S = os.path.dirname(os.path.abspath(__file__))
OUT = f'{S}/verify/codex'; os.makedirs(OUT, exist_ok=True)
SERVER, ALICE = 'http://127.0.0.1:18080', 'ohk_demo_alice_codex'
X = {**os.environ, 'DISPLAY': ':99'}
MSG = 'Alice, is the staging deploy still waiting on your review?'
ANS = 'Approved it just now.'


def sh(c):
    return subprocess.run(c, shell=True, capture_output=True, text=True, env=X).stdout


def pane():
    return subprocess.run(['tmux', 'capture-pane', '-t', 'vcx', '-p'], capture_output=True, text=True).stdout


def applog():
    return open(f'{S}/client/app-desk.log', encoding='utf-8', errors='replace').read()


def wait(pred, timeout):
    t = time.time()
    while time.time() - t < timeout:
        if pred():
            return True
        time.sleep(0.2)
    return False


key = json.loads(sh(f"curl -s -X POST {SERVER}/v1/seat/caller-keys -H 'Authorization: Bearer {ALICE}' "
                    f"-H 'content-type: application/json' -d '{{\"name\":\"Mia\"}}'"))['api_key']
open(f'{S}/codex/mia.key', 'w').write(key)
log0, tee0 = len(applog()), set(os.listdir(f'{S}/tee'))
subprocess.run(['tmux', 'kill-session', '-t', 'vcx'], capture_output=True)
subprocess.run(['tmux', 'new-session', '-d', '-s', 'vcx', '-x', '92', '-y', '24', f'{S}/codex/run_codex.sh'])
time.sleep(10)
for ch in MSG:
    subprocess.run(['tmux', 'send-keys', '-t', 'vcx', '-l', ch]); time.sleep(0.075)
time.sleep(1.2); subprocess.run(['tmux', 'send-keys', '-t', 'vcx', 'Enter'])
wait(lambda: '"event_type":"message.received"' in applog()[log0:], 30); time.sleep(4)
sh('xdotool mousemove 880 514 click 1'); time.sleep(1.2)   # Mia's row (newest, top)
sh('xdotool mousemove 2000 1764 click 1'); time.sleep(0.5)
for ch in ANS:
    sh(f"xdotool type --delay 0 -- {json.dumps(ch)}"); time.sleep(0.05)
time.sleep(0.4); sh('xdotool key ctrl+Return')
ok_back = wait(lambda: ANS[:12] in pane().replace('\n', ' '), 40); time.sleep(4)
open(f'{OUT}/codex_pane.txt', 'w').write(pane())
reqs = []
for f in sorted(set(os.listdir(f'{S}/tee')) - tee0):
    if not f.endswith('-req.bin'):
        continue
    b = open(f'{S}/tee/{f}', 'rb').read()
    for m in re.finditer(rb'(POST|GET) (\S+) HTTP/1.1', b):
        reqs.append({'file': f, 'line': m.group(0).decode(), 'bytes': len(b)})
new = applog()[log0:]
rec = [json.loads(l[l.index('{'):]) for l in new.splitlines() if '"event_type":"message.received"' in l]
res = {'codex_requests': reqs, 'received_events': len(rec), 'received_texts': [r['data'].get('text') for r in rec],
       'received_kinds': [(r['data'].get('request') or {}).get('kind') for r in rec], 'reply_streamed_into_codex': ok_back}
json.dump(res, open(f'{OUT}/result.json', 'w'), indent=1, ensure_ascii=False)
print(json.dumps(res, ensure_ascii=False, indent=1))
subprocess.run(['tmux', 'kill-session', '-t', 'vcx'], capture_output=True)
