"""Log the real Flutter web client (client/build/web, served on :8765) in as Alice, through its own sign-in screen.
Persistent profile → session/client/profile-<name>, so later captures open already connected."""
import asyncio, sys
from playwright.async_api import async_playwright
NAME = sys.argv[1] if len(sys.argv) > 1 else 'desk'; W, H = int(sys.argv[2]) if len(sys.argv) > 2 else 1280, int(sys.argv[3]) if len(sys.argv) > 3 else 800
async def m():
    async with async_playwright() as p:
        ctx = await p.chromium.launch_persistent_context(f'/workspace/repos/openhuman/promo/film/session/client/profile-{NAME}', viewport={'width': W, 'height': H}, device_scale_factor=1, locale='zh-CN')
        pg = ctx.pages[0] if ctx.pages else await ctx.new_page()
        await pg.goto('http://localhost:8765/'); await pg.wait_for_timeout(9000)
        await pg.mouse.click(W / 2, 448 if H == 800 else H * 0.56); await pg.wait_for_timeout(400)
        await pg.keyboard.type('ws://localhost:8765/ws', delay=20)
        await pg.mouse.click(W / 2 - 20, 529 if H == 800 else H * 0.66); await pg.wait_for_timeout(400)
        await pg.keyboard.type('ohk_demo_alice_codex', delay=20)
        await pg.screenshot(path=f'/workspace/work/login_{NAME}_a.png')
        await pg.keyboard.press('Enter'); await pg.wait_for_timeout(6000)
        await pg.screenshot(path=f'/workspace/work/login_{NAME}_b.png')
        await ctx.close()
asyncio.run(m())
