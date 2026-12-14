"""Record a REAL web front end (the product's own UI code, served locally) frame by frame, for compositing.

Two modes, both deterministic enough for a film:
  record()     Chrome VIRTUAL TIME: the page clock advances exactly 1/fps per frame, so CSS transitions, timers, charts and
               counters are frame-exact no matter how slow capture is. First choice.
  record_rt()  Real time with every CSS/Web animation slowed by `rate` (0.02–0.05) through CDP Animation.setPlaybackRate,
               for pages that stall under virtual time (WebGL, heavy pointer-driven hover tilt, CodeMirror tooltips).
Output per scene: OUT/<scene>/0000.webp … (transparent background, DPR 2), info.json {n, fps, w, h, dpr, mouse, clicks, probe}.
The mouse path is SAVED, not baked in (the page's own cursor never renders in headless screenshots anyway): the comp draws the pointer at stage level from info.json so it survives zooms and cuts.

  python3 scripts/capture_app.py scenes.py console prism       # scenes.py defines SCENES = {name: async fn(C)}
  python3 scripts/capture_app.py --list scenes.py

Rules learned the hard way:
  * Record at the size the product is designed for (Zephyr: console 1082×691, minimal home 930×680), DPR 2. Too large or too
    small a window wrecks the UI's proportions. Ask the user for the canonical window size if the repo does not state it.
  * Drive the UI the way a user does (click the real control). If a click "does nothing", the backend/mock is missing that
    command: fix the mock (and send the patch back), never fake the state in the film.
  * Warm the page in virtual time (e.g. 60 s) so live charts are full before frame 0.
"""
import argparse, asyncio, base64, importlib.util, io, json, os, sys, time
from concurrent.futures import ThreadPoolExecutor
from PIL import Image
from playwright.async_api import async_playwright

FPS = 30
W, H, DPR = 1082, 691, 2
URL = 'http://localhost:8765/index.html'
OUT = 'footage'
LOCALE = 'en-US'
REAL_POINTER = False                 # False (default): synthetic pointer events (JS mouseenter/move handlers fire; CSS :hover does NOT).
                                     # True: real CDP input, so CSS :hover works. Safe in record_rt(). Under virtual time (record())
                                     # real input can stall Page.captureScreenshot after a few frames on chrome-headless-shell
                                     # (seen on build 1248, and on Zephyr's 3D-tilt hover cards): then use record_rt() for that scene.
pool = ThreadPoolExecutor(2)

# synthetic pointer events (for pages whose hover effects stall the compositor when real input is injected)
JS_MOVE = '''([x,y])=>{const e=document.elementFromPoint(x,y); const prev=window.__hov||null; const o={bubbles:true,cancelable:true,clientX:x,clientY:y,view:window,pointerType:'mouse',isPrimary:true};
 if(prev!==e){ const pa=[];for(let n=prev;n;n=n.parentElement)pa.push(n); const ea=[];for(let n=e;n;n=n.parentElement)ea.push(n);
   for(const n of pa){ if(!ea.includes(n)){ n.dispatchEvent(new MouseEvent('mouseleave',{...o,bubbles:false})); n.dispatchEvent(new PointerEvent('pointerleave',{...o,bubbles:false})); } }
   if(prev){prev.dispatchEvent(new MouseEvent('mouseout',o));}
   if(e){e.dispatchEvent(new MouseEvent('mouseover',o)); for(const n of ea.reverse()){ if(!pa.includes(n)){ n.dispatchEvent(new PointerEvent('pointerenter',{...o,bubbles:false})); n.dispatchEvent(new MouseEvent('mouseenter',{...o,bubbles:false})); } } }
   window.__hov=e; }
 if(e){ e.dispatchEvent(new PointerEvent('pointermove',o)); e.dispatchEvent(new MouseEvent('mousemove',o)); } }'''
JS_DOWN = '''([x,y])=>{const e=document.elementFromPoint(x,y); if(!e) return; window.__pressEl=e; const o={bubbles:true,cancelable:true,clientX:x,clientY:y,button:0,buttons:1,view:window,pointerId:1,pointerType:'mouse',isPrimary:true}; e.dispatchEvent(new PointerEvent('pointerdown',o)); e.dispatchEvent(new MouseEvent('mousedown',o));}'''
JS_UP = '''([x,y])=>{const e=window.__pressEl||document.elementFromPoint(x,y); if(!e) return; const o={bubbles:true,cancelable:true,clientX:x,clientY:y,button:0,buttons:0,view:window,pointerId:1,pointerType:'mouse',isPrimary:true}; e.dispatchEvent(new PointerEvent('pointerup',o)); e.dispatchEvent(new MouseEvent('mouseup',o)); e.dispatchEvent(new MouseEvent('click',o));}'''


def save_webp(data, path):
    Image.open(io.BytesIO(data)).save(path, 'WEBP', quality=94, method=4)


def smooth(a):                        # quintic smootherstep: a human-looking pointer between keys
    a = max(0.0, min(1.0, a))
    return a * a * a * (a * (a * 6 - 15) + 10)


def mouse_at(keys, t):
    if t <= keys[0][0]:
        return keys[0][1], keys[0][2]
    for (t0, x0, y0), (t1, x1, y1) in zip(keys, keys[1:]):
        if t <= t1:
            a = smooth((t - t0) / max(1e-6, t1 - t0))
            return x0 + (x1 - x0) * a, y0 + (y1 - y0) * a
    return keys[-1][1], keys[-1][2]


async def center(pg, sel):
    r = await pg.evaluate("(s)=>{const e=document.querySelector(s); if(!e) return null; const b=e.getBoundingClientRect(); return [b.x+b.width/2,b.y+b.height/2]}", sel)
    if r is None:
        raise RuntimeError('no element ' + sel)
    return r


async def text_center(pg, text, within='body'):
    """centre of the SMALLEST element whose text contains `text` (robust across i18n'd DOMs)."""
    r = await pg.evaluate("""([t,w])=>{const root=document.querySelector(w)||document.body; let best=null, ba=1e12;
      for(const e of root.querySelectorAll('*')){ if(!(e.textContent||'').includes(t)) continue; const b=e.getBoundingClientRect();
      if(b.width<=0||b.height<=0) continue; const a=b.width*b.height; if(a<ba){ba=a;best=[b.x+b.width/2,b.y+b.height/2];} } return best}""", [text, within])
    if r is None:
        raise RuntimeError('no text ' + text)
    return r


async def transparent(pg, cdp):
    await cdp.send('Emulation.setDefaultBackgroundColorOverride', {'color': {'r': 0, 'g': 0, 'b': 0, 'a': 0}})


async def advance(cdp, ms):
    fut = asyncio.get_event_loop().create_future()
    cdp.once('Emulation.virtualTimeBudgetExpired', lambda e: (not fut.done()) and fut.set_result(1))
    await cdp.send('Emulation.setVirtualTimePolicy', {'policy': 'advance', 'budget': ms})
    await asyncio.wait_for(fut, 20)


async def _open(p, scheme):
    b = await p.chromium.launch()
    ctx = await b.new_context(viewport={'width': W, 'height': H}, device_scale_factor=DPR, locale=LOCALE, color_scheme=scheme, reduced_motion='no-preference')
    pg = await ctx.new_page()
    pg.on('dialog', lambda d: asyncio.ensure_future(d.dismiss()))
    await pg.goto(URL); await pg.wait_for_timeout(2500); await pg.evaluate('document.fonts.ready')
    await pg.mouse.move(W - 2, H - 2)
    return b, ctx, pg, await ctx.new_cdp_session(pg)


async def _shot(cdp):
    for attempt in range(6):
        try:
            r = await asyncio.wait_for(cdp.send('Page.captureScreenshot', {'format': 'png', 'clip': {'x': 0, 'y': 0, 'width': W, 'height': H, 'scale': DPR}}), 4)
            return base64.b64decode(r['data'])
        except asyncio.TimeoutError:          # under virtual time a screenshot can wait for a frame that never comes: nudge the clock
            try:
                await advance(cdp, 16)
            except asyncio.TimeoutError:
                pass
    raise RuntimeError('screenshot failed')


async def record(name, setup, plan, dur, scheme='light', warm=60000):
    """setup(pg,cdp) runs in real time; then the clock is paused; plan(pg,cdp) → {mouse:[(t,x,y)], clicks:[t], acts:[(t, async fn(pg,cdp))]}"""
    os.makedirs(f'{OUT}/{name}', exist_ok=True)
    async with async_playwright() as p:
        b, ctx, pg, cdp = await _open(p, scheme)
        if setup: await setup(pg, cdp)
        await cdp.send('Emulation.setVirtualTimePolicy', {'policy': 'pause'})
        await advance(cdp, warm)
        spec = await plan(pg, cdp)
        mouse = spec.get('mouse') or [(0, W * 0.62, H * 0.86)]; clicks = sorted(spec.get('clicks', [])); acts = sorted(spec.get('acts', []), key=lambda a: a[0])
        n = int(round(dur * FPS)); path, futs, down, downat = [], [], False, 0
        for f in range(n):
            t = f / FPS; x, y = mouse_at(mouse, t)
            for c in clicks:
                if not down and abs(t - c) < 0.5 / FPS: await pg.evaluate(JS_DOWN, [x, y]); down, downat = True, t
            if down and t - downat >= 0.06: await pg.evaluate(JS_UP, [x, y]); down = False
            while acts and acts[0][0] <= t + 1e-6: await acts.pop(0)[1](pg, cdp)
            if not REAL_POINTER:
                await pg.evaluate(JS_MOVE, [x, y]); await advance(cdp, 1000 / FPS)
            else:
                # a real CDP pointer move is only acknowledged when the renderer ticks, and the clock is paused:
                # issue it, THEN advance the frame, then collect the ack. Awaiting the move first deadlocks.
                mv = asyncio.ensure_future(pg.mouse.move(x, y))
                await advance(cdp, 1000 / FPS)
                done, _ = await asyncio.wait([mv], timeout=2.0)
                if not done:
                    print(f'{name}: real pointer move stalled at frame {f}; use REAL_POINTER=False or record_rt() for this scene', flush=True)
            futs.append(pool.submit(save_webp, await _shot(cdp), f'{OUT}/{name}/{f:04d}.webp')); path.append([round(x, 2), round(y, 2)])
        [fu.result() for fu in futs]
        json.dump({'n': n, 'fps': FPS, 'w': W, 'h': H, 'dpr': DPR, 'mouse': path, 'clicks': clicks}, open(f'{OUT}/{name}/info.json', 'w'))
        print(name, n, 'frames'); await b.close()


async def record_rt(name, setup, plan, dur, scheme='light', rate=0.05, probe=None):
    """real time, CSS animations slowed by `rate`; frame f is captured at wall time f/fps/rate (so 30 fps at rate .05 = 1.5 fps wall)."""
    os.makedirs(f'{OUT}/{name}', exist_ok=True)
    async with async_playwright() as p:
        b, ctx, pg, cdp = await _open(p, scheme)
        if setup: await setup(pg, cdp)
        spec = await plan(pg, cdp)
        mouse = spec.get('mouse') or [(0, W * 0.62, H * 0.86)]; clicks = sorted(spec.get('clicks', [])); acts = sorted(spec.get('acts', []), key=lambda a: a[0])
        await cdp.send('Animation.enable'); await cdp.send('Animation.setPlaybackRate', {'playbackRate': rate})
        n = int(round(dur * FPS)); path, futs, down, downat = [], [], False, 0; t0 = time.time()
        for f in range(n):
            t = f / FPS; x, y = mouse_at(mouse, t)
            for c in clicks:
                if not down and abs(t - c) < 0.5 / FPS: await pg.evaluate(JS_DOWN, [x, y]); down, downat = True, t
            if down and t - downat >= 0.06: await pg.evaluate(JS_UP, [x, y]); down = False
            while acts and acts[0][0] <= t + 1e-6: await acts.pop(0)[1](pg, cdp)
            if REAL_POINTER: await pg.mouse.move(x, y)       # real time: real input is safe here, CSS :hover works
            else: await pg.evaluate(JS_MOVE, [x, y])
            wait = t0 + t / rate - time.time()
            if wait > 0: await asyncio.sleep(wait)
            futs.append(pool.submit(save_webp, await _shot(cdp), f'{OUT}/{name}/{f:04d}.webp')); path.append([round(x, 2), round(y, 2)])
        [fu.result() for fu in futs]
        extra = await pg.evaluate(probe) if probe else {}
        json.dump({'n': n, 'fps': FPS, 'w': W, 'h': H, 'dpr': DPR, 'mouse': path, 'clicks': clicks, 'probe': extra}, open(f'{OUT}/{name}/info.json', 'w'))
        print(name, n, 'frames (rt)'); await b.close()


def load_scenes(path):
    spec = importlib.util.spec_from_file_location('scenes', path); mod = importlib.util.module_from_spec(spec)
    sys.modules['capture_app'] = sys.modules[__name__]; spec.loader.exec_module(mod)
    return mod.SCENES


if __name__ == '__main__':
    ap = argparse.ArgumentParser(); ap.add_argument('scenes'); ap.add_argument('names', nargs='*'); ap.add_argument('--list', action='store_true'); ap.add_argument('--real-pointer', action='store_true')
    ap.add_argument('--url', default=URL); ap.add_argument('--out', default=OUT); ap.add_argument('--size', default=f'{W}x{H}'); ap.add_argument('--locale', default=LOCALE)
    a = ap.parse_args()
    URL, OUT, LOCALE, REAL_POINTER = a.url, a.out, a.locale, a.real_pointer; W, H = map(int, a.size.lower().split('x'))
    SC = load_scenes(a.scenes)
    if a.list: print('\n'.join(SC)); sys.exit()
    for nm in a.names or list(SC):
        try:
            asyncio.run(SC[nm](sys.modules[__name__]))
        except Exception as ex:
            import traceback; traceback.print_exc(); print('FAILED', nm, ex, flush=True)
