"""capture_web.py LANG — right after capture_main.py, open the SAME server state in the real Flutter web build
(client/build/web, served same-origin by nginx on :8765) as Alice, and record what she sees: her conversation list with
Leo, Mia and Sam, then Leo's conversation with its history. Frames → session/<LANG>/web/%04d.png at 15 fps (real time),
plus web/info.json. The web build only works since BUG-02 (dart:io HttpClient in the SDK) was fixed.
CanvasKit is served from the build's own canvaskit/ folder (the build points at gstatic, unreachable here)."""
import asyncio, json, os, shutil, sys, time
from playwright.async_api import async_playwright

LANG = sys.argv[1] if len(sys.argv) > 1 else 'en'
S = os.path.dirname(os.path.abspath(__file__))
OUT = f'{S}/{LANG}/web'; shutil.rmtree(OUT, ignore_errors=True); os.makedirs(OUT)
PROF = f'{S}/client/profile-web-{LANG}'
WEB = '/workspace/repos/openhuman/client/build/web/canvaskit/'
W, H = 1320, 840


async def main():
    shutil.rmtree(PROF, ignore_errors=True)
    async with async_playwright() as p:
        ctx = await p.chromium.launch_persistent_context(PROF, viewport={'width': W, 'height': H}, device_scale_factor=2,
                                                         locale='zh-CN' if LANG == 'zh' else 'en-US')

        async def ck(route):
            rel = route.request.url.split('/', 5)[5].split('/', 1)[1]
            path = WEB + rel
            if os.path.exists(path):
                await route.fulfill(path=path, content_type='application/wasm' if path.endswith('.wasm') else 'text/javascript')
            else:
                await route.abort()
        await ctx.route('https://www.gstatic.com/flutter-canvaskit/**', ck)
        pg = ctx.pages[0] if ctx.pages else await ctx.new_page()
        await pg.goto('http://localhost:8765/'); await pg.wait_for_timeout(9000)
        # sign in through the web client's own screen (server URL + Alice's key)
        await pg.mouse.click(W / 2, H * 0.56); await pg.wait_for_timeout(400)
        await pg.keyboard.type('ws://localhost:8765/ws', delay=15)
        await pg.mouse.click(W / 2 - 20, H * 0.66); await pg.wait_for_timeout(400)
        await pg.keyboard.type('ohk_demo_alice_codex', delay=15)
        await pg.keyboard.press('Enter'); await pg.wait_for_timeout(7000)
        # record: list for 2 s, click Leo (third row: oldest), hold 3 s
        frames, t0, i = [], time.time(), 0
        async def grab(sec):
            nonlocal i
            end = time.time() + sec
            while time.time() < end:
                await pg.screenshot(path=f'{OUT}/{i:04d}.png'); frames.append(round(time.time() - t0, 3)); i += 1
                await asyncio.sleep(max(0, 1 / 15 - 0.02))
        await grab(2.0)
        click_t = round(time.time() - t0, 3)
        await pg.mouse.click(140, 255)
        await grab(3.0)
        json.dump({'lang': LANG, 'w': W, 'h': H, 'dpr': 2, 'times': frames, 'click': [click_t, 140, 255]},
                  open(f'{OUT}/info.json', 'w'), indent=1)
        await ctx.close()
    print('web frames', len(frames))

asyncio.run(main())
