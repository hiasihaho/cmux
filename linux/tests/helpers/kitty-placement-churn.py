#!/usr/bin/env python3
"""Kitty-graphics placement churn: the load that crashed the daily.

Runs INSIDE a Ghostty pane. Transmits a few tiny images once, then keeps
placing, deleting and re-placing them at random cells and random z
layers while printing lines so the screen scrolls. Each change marks the
terminal's image storage dirty, so the renderer thread rebuilds its
placement list (image.zig State.kittyUpdate) as fast as the pane can
render — the moment the GTK thread's draw (State.draw) used to read that
list without a common lock. Deletes make the list SHRINK between frames,
which is what turned the race into `index out of bounds` panics
(2026-12-18, four SIGABRTs of the daily while Claude Code drew PNG
thumbnails).

    kitty-placement-churn.py <seconds> [marker-file]

Writes the iteration count to marker-file when it finishes, so a caller
can tell "survived the whole run" from "the pane died with the app".
stdlib only; responses are suppressed (q=2) so nothing leaks into the
shell's input.
"""
import base64
import os
import random
import sys
import time

seconds = float(sys.argv[1]) if len(sys.argv) > 1 else 30.0
marker = sys.argv[2] if len(sys.argv) > 2 else None
out = sys.stdout.buffer

try:
    cols, rows = os.get_terminal_size()
except OSError:
    cols, rows = 80, 24


def apc(control, payload=b""):
    out.write(b"\x1b_G" + control.encode())
    if payload:
        out.write(b";" + payload)
    out.write(b"\x1b\\")


IMAGES = range(1, 9)
SIDE = 8
for image in IMAGES:
    rgb = bytes(random.randrange(256) for _ in range(3))
    apc(f"a=t,f=24,s={SIDE},v={SIDE},i={image},q=2",
        base64.b64encode(rgb * (SIDE * SIDE)))

# All three draw buckets: below the cell backgrounds (z < INT32_MIN/2),
# below the text (z < 0), above the text (z >= 0). Mixing them keeps the
# two stored bounds, kitty_bg_end and kitty_text_end, moving.
Z_VALUES = (-1073741825, -1073741900, -7, -1, 0, 3, 9)

deadline = time.monotonic() + seconds
n = 0
while time.monotonic() < deadline:
    for _ in range(random.randrange(4, 24)):
        row = random.randrange(1, max(2, rows - 1))
        col = random.randrange(1, max(2, cols - 2))
        out.write(b"\x1b[%d;%dH" % (row, col))
        apc(f"a=p,i={random.choice(IMAGES)},p={random.randrange(1, 40)},"
            f"z={random.choice(Z_VALUES)},c=2,r=1,C=1,q=2")
    for _ in range(random.randrange(0, 30)):
        apc(f"a=d,d=i,i={random.choice(IMAGES)},p={random.randrange(1, 40)},q=2")
    if random.random() < 0.25:
        apc("a=d,d=a,q=2")  # every visible placement, image data kept
    out.write(b"\x1b[%d;1Hchurn %d\n" % (rows, n))  # scroll: moves the pins
    out.flush()
    n += 1
    time.sleep(0.002)

apc("a=d,d=A,q=2")  # placements and image data
out.write(b"\x1b[%d;1H\nkitty-placement-churn: %d iterations\n" % (rows, n))
out.flush()
if marker:
    with open(marker, "w") as f:
        f.write(f"{n}\n")
