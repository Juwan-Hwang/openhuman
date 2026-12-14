"""capture_main.py LANG — record ONE real OpenHuman session for the film, both sides at once.

Everything here is real software talking to a real local server (session/srv/run_server.sh, memory backend):
  * Leo writes from Claude Code (tmux pane `cc`, snapshotted every 0.1 s with colours)
  * the request reaches Alice's real OpenHuman Linux desktop client (Xvfb :99, recorded with ffmpeg x11grab at 30 fps)
  * Alice opens Leo's tools in the client's details pane and runs his Bash tool (npm test) in his repo: a real tool call that
    Claude Code executes after Leo approves it; the result comes back to her pane
  * Alice types her reply in the client's composer (xdotool keystrokes) and sends it (Ctrl+Enter = send and end the turn)
  * the reply streams back into Claude Code
  * then Mia (Codex CLI, pane `cx`) and Sam (curl) reach the same Alice; each becomes its own conversation
The replies are typed by this script into the real client — the film says so in its README. Nothing generates text.
Times of every action go to session/<LANG>/timeline.json (wall clock, plus the recording's start).
"""
import json, os, random, shlex, subprocess, sys, time, threading

LANG = sys.argv[1] if len(sys.argv) > 1 else 'en'
S = os.path.dirname(os.path.abspath(__file__))
OUT = f'{S}/{LANG}'
os.makedirs(OUT, exist_ok=True)
SERVER = 'http://127.0.0.1:18080'
ALICE = 'ohk_demo_alice_codex'          # the in-memory dev identity's own key (local, throwaway)
X = {'DISPLAY': ':99', **os.environ}
WIN = (600, 240, 2640, 1680)            # client window on the virtual screen (1320×840 logical at GDK_SCALE=2)
rng = random.Random(7)

TEXT = {
    'en': {
        'leo': 'Alice, got 10 minutes to look at the API design before 5?',
        'alice': 'Ran your tests: all 4 pass. Ship it.',
        'mia': 'Alice, is staging still waiting on your review?',
        'alice_mia': 'Saw it: Staging: web 4f2a1c. Approved.',
        'sam': 'Hi Alice, lunch tomorrow?',
        'alice_sam': 'Yes! 12:30, usual place.',
    },
    'zh': {
        'leo': 'Alice，五点前能帮我看一下接口设计吗？大概十分钟',
        'alice': '跑了你的测试，4 个全过，可以上线',
        'mia': 'Alice，预发布环境还在等你审核吗？',
        'alice_mia': '看到了：Staging: web 4f2a1c，批准',
        'sam': 'Alice，明天一起吃午饭？',
        'alice_sam': '好呀，十二点半老地方',
    },
}[LANG]
# the tools Alice runs from the client's details pane (real tool calls: the callers' own tools execute on their machines)
CMD_LEO, CMD_MIA = 'npm test', 'git log --oneline -3'   # (cat would be folded by Codex into "Explored · Read")
TL = {'lang': LANG, 'events': []}
T0 = time.time()


def ev(kind, **kw):
    TL['events'].append({'t': round(time.time() - T0, 3), 'kind': kind, **kw})
    print(f"{time.time() - T0:7.2f} {kind} {kw}", flush=True)


def sh(cmd, **kw):
    return subprocess.run(cmd, shell=True, capture_output=True, text=True, env=X, **kw).stdout


def make_key(name):
    out = sh(f"curl -s -X POST {SERVER}/v1/seat/caller-keys -H 'Authorization: Bearer {ALICE}' -H 'content-type: application/json' -d '{{\"name\":\"{name}\"}}'")
    return json.loads(out)['api_key']


def snap_loop(sess, d, stop):
    os.makedirs(d, exist_ok=True); i = 0
    with open(f'{d}/times.txt', 'w') as tf:
        while not stop.is_set():
            a = subprocess.run(['tmux', 'capture-pane', '-t', sess, '-e', '-p'], capture_output=True, text=True).stdout
            open(f'{d}/{i:05d}.ans', 'w').write(a); tf.write(f'{time.time() - T0:.3f}\n'); tf.flush(); i += 1
            time.sleep(0.1)


def tmux_type(sess, text, cps=15.0):
    for ch in text:
        subprocess.run(['tmux', 'send-keys', '-t', sess, '-l', ch])
        time.sleep(max(0.03, rng.gauss(1 / cps, 0.25 / cps)))


def pane(sess):
    return subprocess.run(['tmux', 'capture-pane', '-t', sess, '-p'], capture_output=True, text=True).stdout


def wait_for(pred, timeout=60, step=0.1):
    t = time.time()
    while time.time() - t < timeout:
        if pred(): return True
        time.sleep(step)
    return False


def applog():
    return open(f'{S}/client/app-desk.log', encoding='utf-8', errors='replace').read()


def received_count():
    return applog().count('"event_type":"message.received"')


def x_click(lx, ly):                 # logical client coords → screen
    sh(f'xdotool mousemove {WIN[0] + lx * 2} {WIN[1] + ly * 2} click 1')


def x_type(text, cps=11.0):
    # xdotool's own typing drops characters under load: send one character at a time (CJK via the unicode path)
    for ch in text:
        if ord(ch) > 0x7f:   # CJK: XTest with a held mapping (client/xtype.py); xdotool's remap-and-revert drops characters in GTK
            sh(f"python3 {S}/client/xtype.py {shlex.quote(ch)}")
        else:
            sh(f"xdotool type --delay 0 -- {shlex.quote(ch)}")   # quoted, never json.dumps (it escapes CJK as \\uXXXX)
        time.sleep(max(0.03, rng.gauss(1 / cps, 0.3 / cps)))


def x_press(lx, ly):                 # a real press (down, hold, up): Flutter on Xvfb misses a zero-length click now and then
    sh(f'xdotool mousemove {WIN[0] + lx * 2} {WIN[1] + ly * 2}'); time.sleep(0.15)
    sh('xdotool mousedown 1'); time.sleep(0.08); sh('xdotool mouseup 1')


def x_ascii(text, cps=11.0):
    for ch in text:
        sh(f"xdotool type --delay 0 -- {shlex.quote(ch)}"); time.sleep(max(0.03, rng.gauss(1 / cps, 0.3 / cps)))


def count(kind):
    return applog().count(f'"event_type":"{kind}"')


def main():
    keys = {n: make_key(n) for n in ['Leo', 'Mia', 'Sam']}
    open(f'{S}/cc/leo.key', 'w').write(keys['Leo']); open(f'{S}/codex/mia.key', 'w').write(keys['Mia'])
    # Leo's and Mia's own repos, fresh (same history every take)
    subprocess.run(['sh', f'{S}/cc/make_repo.sh'], check=True); subprocess.run(['sh', f'{S}/codex/make_repo.sh'], check=True)
    cj = f'{S}/cc/home/.claude.json'; d = json.load(open(cj))          # Claude Code's own "use this API key?" answer, pre-approved
    d['customApiKeyResponses'] = {'approved': [keys['Leo'][-20:]], 'rejected': []}
    d.setdefault('projects', {}).setdefault(f'{S}/cc/work/api-design', {})['hasTrustDialogAccepted'] = True   # Leo trusts his own repo
    json.dump(d, open(cj, 'w'), indent=1)
    for s in ('cc', 'cx'): subprocess.run(['tmux', 'kill-session', '-t', s], capture_output=True)
    # focus-events on: otherwise Claude Code prints a hint about the capture rig's tmux config above its prompt.
    # --verbose: Claude Code then shows the tool call it runs and its output in full (Bash(npm test) └ …), not "Ran 1 shell command"
    subprocess.run(['tmux', 'new-session', '-d', '-s', 'cc', '-x', '92', '-y', '24', f'env CC_EXTRA=--verbose {S}/cc/run_cc.sh', ';', 'set-option', '-g', 'focus-events', 'on'])
    subprocess.run(['tmux', 'new-session', '-d', '-s', 'cx', '-x', '92', '-y', '24', f'{S}/codex/run_codex.sh'])
    time.sleep(9)
    stop = threading.Event()
    for s, d in (('cc', f'{OUT}/cc_snaps'), ('cx', f'{OUT}/cx_snaps')):
        threading.Thread(target=snap_loop, args=(s, d, stop), daemon=True).start()
    rec = subprocess.Popen(['ffmpeg', '-loglevel', 'error', '-y', '-f', 'x11grab', '-framerate', '30', '-video_size', f'{WIN[2]}x{WIN[3]}',
                            '-i', f':99.0+{WIN[0]},{WIN[1]}', '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '6', '-pix_fmt', 'yuv444p',
                            f'{OUT}/client.mkv'], env=X, stdin=subprocess.PIPE)
    ev('rec_start'); time.sleep(2.0)

    # 1 · Leo writes from Claude Code
    n0 = received_count()
    ev('cc_type_start'); tmux_type('cc', TEXT['leo']); ev('cc_type_end')
    time.sleep(0.5); subprocess.run(['tmux', 'send-keys', '-t', 'cc', 'Enter']); ev('cc_enter')
    wait_for(lambda: received_count() > n0, 60); ev('alice_received')
    time.sleep(1.5)
    # 2 · Alice runs Leo's Bash tool from her details pane: open it, unfold 高级 (his tools), scroll to Bash, fill, 执行
    x_press(1250, 31); time.sleep(1.2); ev('alice_details')
    x_press(1030, 452); time.sleep(1.0)
    sh(f'xdotool mousemove {WIN[0] + 1150 * 2} {WIN[1] + 600 * 2}')
    for _ in range(6): sh('xdotool click 5'); time.sleep(0.1)
    time.sleep(0.8); ev('alice_tools')
    x_press(1150, 544); time.sleep(1.0); ev('alice_bash_open')
    x_press(1150, 641); time.sleep(0.5); ev('alice_cmd_type_start'); x_ascii(CMD_LEO); ev('alice_cmd_type_end'); time.sleep(1.2)
    r0 = count('tool.result')
    x_press(1150, 747); ev('alice_exec')
    # 3 · on Leo's machine: Claude Code asks him first (his permission prompt), he approves, the command runs
    wait_for(lambda: 'Do you want to proceed?' in pane('cc'), 30); ev('cc_perm')
    time.sleep(1.0); subprocess.run(['tmux', 'send-keys', '-t', 'cc', 'Enter']); ev('leo_approve')
    wait_for(lambda: 'pass 4' in pane('cc'), 30); ev('cc_tool_out')
    wait_for(lambda: count('tool.result') > r0, 30); ev('alice_result')
    # the result lands at the bottom of the pane: scroll it up into view
    time.sleep(0.8); sh(f'xdotool mousemove {WIN[0] + 1150 * 2} {WIN[1] + 600 * 2}')
    for _ in range(4): sh('xdotool click 5'); time.sleep(0.1)
    ev('alice_result_scroll'); time.sleep(2.0)
    # 4 · Alice answers in the composer (Ctrl+Enter = send and end the turn)
    x_press(630, 762); time.sleep(0.6); ev('alice_type_start')
    x_type(TEXT['alice']); ev('alice_type_end'); time.sleep(0.6)
    sh('xdotool key ctrl+Return'); ev('alice_send')
    probe = TEXT['alice'][:12]
    wait_for(lambda: probe in pane('cc').replace('\n', ''), 60); ev('cc_reply_shown')
    time.sleep(2.5)
    # 5 · Mia, from Codex; Alice runs Mia's exec_command in Mia's repo, then answers
    n1 = received_count()
    # Codex treats fast keystrokes as a paste burst: type at ≤13 cps and pause before Enter
    ev('cx_type_start'); tmux_type('cx', TEXT['mia'], cps=13.0); ev('cx_type_end')
    time.sleep(1.2); subprocess.run(['tmux', 'send-keys', '-t', 'cx', 'Enter']); ev('cx_enter')
    wait_for(lambda: received_count() > n1, 60); ev('alice_received_mia')
    time.sleep(1.5)
    x_press(140, 137); time.sleep(1.5); ev('alice_open_mia')
    # her pane, scrolled to a known place (top, then 10 notches): Mia's first tool, exec_command, sits at y 196
    sh(f'xdotool mousemove {WIN[0] + 1150 * 2} {WIN[1] + 600 * 2}')
    for _ in range(30): sh('xdotool click 4'); time.sleep(0.03)
    time.sleep(0.5)
    for _ in range(10): sh('xdotool click 5'); time.sleep(0.1)
    time.sleep(1.0)
    x_press(1150, 196); time.sleep(1.0)
    x_press(1150, 293); time.sleep(0.5); x_ascii(CMD_MIA); time.sleep(1.2)
    r1 = count('tool.result')
    x_press(1150, 399); ev('alice_exec_mia')
    wait_for(lambda: count('tool.result') > r1, 30); ev('alice_result_mia')
    wait_for(lambda: '4f2a1c' in pane('cx'), 10); ev('cx_tool_out')
    time.sleep(1.2)
    x_press(630, 762); time.sleep(0.6); x_type(TEXT['alice_mia']); time.sleep(0.6)
    sh('xdotool key ctrl+Return'); ev('alice_mia_send')
    wait_for(lambda: TEXT['alice_mia'][:10] in pane('cx').replace('\n', ''), 40); ev('cx_reply_shown')
    time.sleep(1.5)
    # 6 · Sam, with nothing but curl
    n2 = received_count()
    body = json.dumps({'model': 'openhuman-human', 'messages': [{'role': 'user', 'content': TEXT['sam']}], 'stream': True}, ensure_ascii=False)
    open(f'{OUT}/sam_request.json', 'w').write(body)
    curl = subprocess.Popen(['curl', '-sN', f'{SERVER.replace("18080", "18081")}/v1/chat/completions', '-H', f'Authorization: Bearer {keys["Sam"]}',
                             '-H', 'Content-Type: application/json', '-d', body], stdout=open(f'{OUT}/sam_sse.txt', 'w'), env=X)
    ev('curl_sent')
    wait_for(lambda: received_count() > n2, 60); ev('alice_received_sam')
    time.sleep(2.0)
    # Alice answers Sam too (his conversation is the newest row), so curl's stream runs to data: [DONE]
    x_press(140, 137); time.sleep(1.2); ev('alice_open_sam')
    x_press(630, 762); time.sleep(0.6); ev('alice2_type_start')
    x_type(TEXT['alice_sam']); ev('alice2_type_end'); time.sleep(0.6)
    sh('xdotool key ctrl+Return'); ev('alice2_send')
    wait_for(lambda: '[DONE]' in open(f'{OUT}/sam_sse.txt').read(), 40); ev('sam_done')
    time.sleep(2.5)
    ev('rec_stop'); rec.stdin.write(b'q'); rec.stdin.flush(); rec.wait(20)
    stop.set(); time.sleep(0.3); curl.terminate()
    json.dump(TL, open(f'{OUT}/timeline.json', 'w'), indent=1, ensure_ascii=False)
    # keep this session's own client and server logs (the next run overwrites the shared ones)
    import shutil
    shutil.copy(f'{S}/client/app-desk.log', f'{OUT}/client.log'); shutil.copy(f'{S}/srv/server.log', f'{OUT}/server.log')
    # the same state, as Alice sees it in the web build
    subprocess.run(['python3', f'{S}/capture_web.py', LANG], env={**os.environ, 'NO_PROXY': '127.0.0.1,localhost', 'no_proxy': '127.0.0.1,localhost'})
    # the tee proxy's raw request/response pairs belong to this session (go.sh wipes the shared tee/ on the next run)
    shutil.copytree(f'{S}/tee', f'{OUT}/tee', dirs_exist_ok=True)
    print('done', OUT)


if __name__ == '__main__':
    main()
