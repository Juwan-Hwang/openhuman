"""Example scene file for capture_app.py (patterns from the Zephyr film). Each scene is `async def scene(C)` where C is the
capture_app module (C.record, C.record_rt, C.center, C.text_center, C.transparent, C.W/H ...).

  python3 -m http.server 8765 --directory app &          # the product's REAL front end + its demo/mock backend
  python3 scripts/capture_app.py scripts/scenes_example.py home --size 1082x691 --locale zh-CN
"""


async def home(C):
    async def setup(pg, cdp):
        await C.transparent(pg, cdp)                              # transparent page background: the comp supplies the ground

    async def plan(pg, cdp):
        tg = await C.center(pg, '#sys-proxy-toggle + .switch-slider')     # measure real targets from the DOM; never hard-code
        return {'mouse': [(0, 640, 610), (0.9, 640, 610), (1.75, tg[0] - 6, tg[1] + 2), (4.0, tg[0] - 4, tg[1] + 3), (5.4, tg[0] - 60, tg[1] + 70)],
                'clicks': [1.95]}                                 # click lands ~0.2 s after the pointer arrives: it reads as intent
    await C.record('home', setup, plan, 5.4, scheme='light', warm=60000)


async def autocomplete(C):
    """Typing in a real CodeMirror editor so the product's autocomplete pops up and is accepted (Zephyr 'Prism' shot).
    CodeMirror tooltips stall under virtual time → real-time capture with animations slowed 55×."""
    PROBE = """(()=>{const L=[...document.querySelectorAll('.cm-line')].map(l=>{const r=l.getBoundingClientRect();return [l.textContent,r.x,r.y,r.width,r.height]});
      const tip=document.querySelector('.cm-tooltip-autocomplete');const tr=tip?tip.getBoundingClientRect():null;return {lines:L, tip:tr?[tr.x,tr.y,tr.width,tr.height]:null}})()"""

    def key(k):
        async def f(pg, cdp): await pg.keyboard.press(k)
        return f

    def typ(ch):
        async def f(pg, cdp): await pg.keyboard.type(ch)
        return f

    async def setup(pg, cdp):
        await C.transparent(pg, cdp)
        await pg.focus('.cm-content'); await pg.wait_for_timeout(300)

    async def plan(pg, cdp):
        acts = [(0.25, key('Control+Home'))] + [(0.4 + 0.05 * i, key('ArrowDown')) for i in range(4)]
        acts += [(1.0, typ('p')), (1.2, typ('r')), (1.4, typ('o')), (1.75, typ('x')), (1.95, typ('y')), (2.75, key('Enter')), (3.1, typ(':')), (3.35, key('Escape'))]
        return {'mouse': [(0, 700, 400), (4.6, 730, 420)], 'acts': acts}
    await C.record_rt('autocomplete', setup, plan, 4.6, rate=0.018, probe=PROBE)


async def languages(C):
    """Cycle every UI language on the beat by clicking the real language picker (Zephyr: 14 languages, RTL mirrors)."""
    LANGS = ['en', 'ja', 'ko', 'ru', 'es', 'ar', 'zh']
    T0, DT = 0.45, 60 / 124 / 2                                   # one language per eighth note at 124 BPM

    def pick(l):
        async def f(pg, cdp): await pg.evaluate(f"document.querySelector('[data-lang-value={l}]').click()")
        return f

    async def plan(pg, cdp):
        return {'mouse': [(0, C.W - 2, C.H - 2)], 'acts': [(T0 + i * DT, pick(l)) for i, l in enumerate(LANGS)]}
    await C.record_rt('languages', C.transparent, plan, T0 + len(LANGS) * DT + 0.6, rate=0.05)


SCENES = {'home': home, 'autocomplete': autocomplete, 'languages': languages}
