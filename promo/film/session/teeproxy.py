"""teeproxy.py LISTEN_PORT UPSTREAM_PORT OUTDIR — a byte-exact TCP tee in front of the local OpenHuman server.

Used only while capturing the film: every caller connection's request bytes (what Claude Code / Codex really send) and
the server's response bytes are written to OUTDIR/<n>-req.bin / <n>-resp.bin, untouched, so the film can show the real
size of the wrapper a tool puts around one typed sentence. Responses (SSE included) pass through unbuffered.
"""
import asyncio, os, sys, itertools

LISTEN, UP, OUT = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
os.makedirs(OUT, exist_ok=True)
CNT = itertools.count(1)


async def pump(r, w, f):
    try:
        while True:
            b = await r.read(65536)
            if not b:
                break
            f.write(b); f.flush()
            w.write(b); await w.drain()
    except Exception:
        pass
    finally:
        try:
            w.close()
        except Exception:
            pass


async def handle(cr, cw):
    n = next(CNT)
    ur, uw = await asyncio.open_connection('127.0.0.1', UP)
    with open(f'{OUT}/{n:04d}-req.bin', 'wb') as fq, open(f'{OUT}/{n:04d}-resp.bin', 'wb') as fs:
        await asyncio.gather(pump(cr, uw, fq), pump(ur, cw, fs))


async def main():
    s = await asyncio.start_server(handle, '127.0.0.1', LISTEN)
    async with s:
        await s.serve_forever()

asyncio.run(main())
