"""xtype.py TEXT — type TEXT (CJK included) into the focused X window through XTest, one keypress per character.

xdotool types a non-keymap character by remapping a scratch keycode, pressing it and reverting the mapping at once; the
GTK client reads the keymap after the revert and drops the character (only the first CJK character of a reply arrived).
Here each character gets a keycode from a rotating pool, the mapping is left in place, and GTK is given time to see the
MappingNotify before the press. ASCII goes through the same path. Used by capture_main.py for Alice's typing."""
import ctypes, os, sys, time

x11 = ctypes.CDLL('libX11.so.6'); xt = ctypes.CDLL('libXtst.so.6')
x11.XOpenDisplay.restype = ctypes.c_void_p
x11.XGetKeyboardMapping.restype = ctypes.POINTER(ctypes.c_ulong)
dpy = ctypes.c_void_p(x11.XOpenDisplay(os.environ.get('DISPLAY', ':99').encode()))
lo, hi, per = ctypes.c_int(), ctypes.c_int(), ctypes.c_int()
x11.XDisplayKeycodes(dpy, ctypes.byref(lo), ctypes.byref(hi))
n = hi.value - lo.value + 1
m = x11.XGetKeyboardMapping(dpy, ctypes.c_ubyte(lo.value), n, ctypes.byref(per))
# unassigned keycodes, plus the ones this script already gave a Unicode keysym (>= 0x1000000) on an earlier call
POOL = [lo.value + i for i in range(n) if lo.value + i > 8 and all(m[i * per.value + j] == 0 or m[i * per.value + j] >= 0x1000000 for j in range(per.value))]
STATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '.xtype_slot')


def press(ch, slot):
    k = POOL[slot % len(POOL)]
    sym = (ctypes.c_ulong * 2)(0x1000000 + ord(ch), 0x1000000 + ord(ch))
    x11.XChangeKeyboardMapping(dpy, k, 2, sym, 1); x11.XSync(dpy, 0)
    time.sleep(0.06)                                      # let the client process MappingNotify first
    xt.XTestFakeKeyEvent(dpy, k, 1, 0); xt.XTestFakeKeyEvent(dpy, k, 0, 0); x11.XSync(dpy, 0)


slot = int(open(STATE).read()) if os.path.exists(STATE) else 0
for ch in sys.argv[1]:
    press(ch, slot); slot += 1
open(STATE, 'w').write(str(slot))
