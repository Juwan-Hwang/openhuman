"""verify_web.py — BUG-02 real-usage check: the Flutter web build (client/build/web via nginx on :8765, same origin as the
server) signs in as Alice through its own sign-in screen, then must load the conversation list and a conversation's history
over REST (no "无法加载"). Evidence: session/verify/web/ (screenshots, console, REST calls with status codes)."""
import asyncio, json, os, shutil
from playwright.async_api import async_playwright

S = os.path.dirname(os.path.abspath(__file__))
OUT = f'{S}/verify/web'; os.makedirs(OUT, exist_ok=True)
PROF = f'{S}/client/profile-webcheck'
W, H = 1280, 800


async def main():
    shutil.rmtree(PROF, ignore_errors=True)
    log, rest = [], []
    async with async_playwright() as p:
        ctx = await p.chromium.launch_persistent_context(PROF, viewport={'width': W, 'height': H}, device_scale_factor=1, locale='zh-CN')
        pg = ctx.pages[0] if ctx.pages else await ctx.new_page()
        # the build points CanvasKit at gstatic; serve the identical copy bundled in build/web/canvaskit instead
        WEB = '/workspace/repos/openhuman/client/build/web/canvaskit/'
        async def ck(route):
            rel = route.request.url.split('/', 5)[5].split('/', 1)[1] if route.request.url.count('/') > 5 else ''
            path = WEB + rel
            if os.path.exists(path):
                await route.fulfill(path=path, content_type='application/wasm' if path.endswith('.wasm') else 'text/javascript')
            else:
                await route.abort()
        await ctx.route('https://www.gstatic.com/flutter-canvaskit/**', ck)
        pg.on('console', lambda m: log.append(f'{m.type}: {m.text}'))
        pg.on('pageerror', lambda e: log.append(f'PAGEERROR: {e}'))
        pg.on('response', lambda r: rest.append({'url': r.url.replace('http://localhost:8765', ''), 'status': r.status}) if '/v1/' in r.url else None)
        await pg.goto('http://localhost:8765/'); await pg.wait_for_timeout(9000)
        await pg.mouse.click(W / 2, 448); await pg.wait_for_timeout(400)
        await pg.keyboard.type('ws://localhost:8765/ws', delay=20)
        await pg.mouse.click(W / 2 - 20, 529); await pg.wait_for_timeout(400)
        await pg.keyboard.type('ohk_demo_alice_codex', delay=20)
        await pg.keyboard.press('Enter'); await pg.wait_for_timeout(8000)
        await pg.screenshot(path=f'{OUT}/1_list.png')
        # open the first conversation in the sidebar (rows start under the "对话" header)
        await pg.mouse.click(140, 130); await pg.wait_for_timeout(5000)
        await pg.screenshot(path=f'{OUT}/2_history.png')
        await ctx.close()
    bad = [l for l in log if '无法加载' in l or 'Unsupported operation' in l or 'PAGEERROR' in l or 'HttpClient' in l]
    res = {'rest_calls': rest, 'errors': bad, 'console_tail': log[-15:]}
    json.dump(res, open(f'{OUT}/result.json', 'w'), indent=1, ensure_ascii=False)
    print(json.dumps({'rest_calls': rest[:12], 'errors': bad}, ensure_ascii=False, indent=1))

asyncio.run(main())
