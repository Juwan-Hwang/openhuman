"""verify_aux.py CC_PATH TAG — real-usage check for the auxiliary-request fix (BUG-03).

Real Claude Code (the version on CC_PATH) writes one sentence to Alice through the local server; the real Linux client
(already running on :99) must show ONE conversation from Leo, Alice answers in it through the composer, and the
answer must stream back into Claude Code. Evidence goes to session/verify/<TAG>/.
"""
import json, os, subprocess, sys, time

S = os.path.dirname(os.path.abspath(__file__))
CC_PATH, TAG = sys.argv[1], sys.argv[2]
OUT = f'{S}/verify/{TAG}'; os.makedirs(OUT, exist_ok=True)
SERVER, ALICE = 'http://127.0.0.1:18080', 'ohk_demo_alice_codex'
X = {**os.environ, 'DISPLAY': ':99'}
WIN = (600, 240)
MSG = 'Alice, quick check: are you free at 4?'
ANS = 'Yes, 4 works. Call me.'


def sh(c):
    return subprocess.run(c, shell=True, capture_output=True, text=True, env=X).stdout


def pane():
    return subprocess.run(['tmux', 'capture-pane', '-t', 'vcc', '-p'], capture_output=True, text=True).stdout


def applog():
    return open(f'{S}/client/app-desk.log', encoding='utf-8', errors='replace').read()


def shot(name):
    sh(f'ffmpeg -loglevel error -y -f x11grab -video_size 2640x1680 -i :99.0+600,240 -frames:v 1 -vf scale=1320:-1 {OUT}/{name}.png')


def wait(pred, timeout):
    t = time.time()
    while time.time() - t < timeout:
        if pred():
            return True
        time.sleep(0.2)
    return False


key = json.loads(sh(f"curl -s -X POST {SERVER}/v1/seat/caller-keys -H 'Authorization: Bearer {ALICE}' "
                    f"-H 'content-type: application/json' -d '{{\"name\":\"Leo\"}}'"))['api_key']
open(f'{S}/cc/leo.key', 'w').write(key)
cj = f'{S}/cc/home/.claude.json'; d = json.load(open(cj))
d['customApiKeyResponses'] = {'approved': [key[-20:]], 'rejected': []}; json.dump(d, open(cj, 'w'), indent=1)
log0 = len(applog())
subprocess.run(['tmux', 'kill-session', '-t', 'vcc'], capture_output=True)
subprocess.run(['tmux', 'new-session', '-d', '-s', 'vcc', '-x', '92', '-y', '24', f'env CC_PATH={CC_PATH} {S}/cc/run_cc.sh'])
time.sleep(9)
for ch in MSG:
    subprocess.run(['tmux', 'send-keys', '-t', 'vcc', '-l', ch]); time.sleep(0.04)
time.sleep(0.4); subprocess.run(['tmux', 'send-keys', '-t', 'vcc', 'Enter'])
ok_recv = wait(lambda: '"event_type":"message.received"' in applog()[log0:], 30)
time.sleep(3)
new = applog()[log0:]
rec = [l for l in new.splitlines() if '"event_type":"message.received"' in l]
started = [l for l in new.splitlines() if '"event_type":"conversation.started"' in l]
shot('1_received')
# Alice answers in the open conversation, through the real composer
sh(f'xdotool mousemove {WIN[0] + 700 * 2} {WIN[1] + 762 * 2} click 1'); time.sleep(0.5)
for ch in ANS:
    sh(f"xdotool type --delay 0 -- {json.dumps(ch)}"); time.sleep(0.05)
time.sleep(0.4); sh('xdotool key ctrl+Return')
ok_back = wait(lambda: ANS[:14] in pane().replace('\n', ' '), 40)
time.sleep(1.5)
open(f'{OUT}/cc_pane.txt', 'w').write(pane()); shot('2_answered')
res = {'cc_path': CC_PATH, 'received_events': len(rec), 'conversation_started': len(started),
       'received_texts': [json.loads(l[l.index('{'):])['data'].get('text') for l in rec if '{' in l],
       'reply_streamed_into_cc': ok_back}
json.dump(res, open(f'{OUT}/result.json', 'w'), indent=1, ensure_ascii=False)
print(json.dumps(res, ensure_ascii=False))
subprocess.run(['tmux', 'kill-session', '-t', 'vcc'], capture_output=True)
