"""qa_overlap.py LANG T0 T1 — every frame in [T0, T1): the visible SSE chunk line(s) must not overlap any headline block
(launch-film QA; the ZH thesis chunk once sat in the gap between headline lines 1 and 2). Prints a verdict per cut."""
import asyncio, json, sys
from playwright.async_api import async_playwright
L, T0, T1 = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
JS = """() => {
  const vis = (e) => e && parseFloat(getComputedStyle(e).opacity) > 0.02 && e.innerHTML.trim() !== '';
  const R = (e) => { const r = e.getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom]; };
  const logs = [...document.querySelectorAll('.sse'), document.getElementById('caplog')].filter(vis).map(R);
  const blocks = [...document.querySelectorAll('.big, #cap')].filter((e) => parseFloat(getComputedStyle(e).opacity) > 0.02);
  const words = []; for (const b of blocks) for (const w of b.querySelectorAll('.wd')) if (parseFloat(getComputedStyle(w).opacity) > 0.02) words.push(R(w));
  const hit = []; for (const a of logs) for (const b of words) if (a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3]) hit.push([a, b]);
  return { logs: logs.length, hits: hit.length, minGap: Math.min(999, ...logs.flatMap((a) => words.map((b) => b[1] - a[3]).filter((g) => g > -999))) };
}"""
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(); pg = await b.new_page(viewport={'width': 1920, 'height': 1080})
        await pg.goto(f'http://localhost:8777/{__import__('os').environ.get('COMP','comp.html')}?lang={L}'); await pg.wait_for_function('window.__ready'); await pg.evaluate('window.__ready')
        bad, n, gaps = [], 0, []
        f = int(round(T0 * 30))
        while f < int(round(T1 * 30)):
            t = f / 30; await pg.evaluate(f'window.__seek({t})'); r = await pg.evaluate(JS); n += 1
            if r['hits']: bad.append(round(t, 3))
            f += 1
        print(json.dumps({'lang': L, 'range': [T0, T1], 'frames': n, 'overlap_frames': bad[:50], 'n_overlap': len(bad)}))
        await b.close()
asyncio.run(main())
