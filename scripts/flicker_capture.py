#!/usr/bin/env python3
"""Measure the visible flicker while the Ecilaes window is resized.

Cropping the screenshot using the size Hyprland reports for the window mixes
the old window with whatever was behind it: the reported size changes the
instant the resize is dispatched, while the window surface takes a moment to
catch up. That measures the resize, not the app.

This script instead samples a fixed probe rectangle in the middle of the
screen - an area covered by the app both before and after the resize - and
reports, for each captured frame, how much of that area still shows the
app's content.

A frame where the probe area shows the desktop instead of the app is a frame
where the subsurface was not presented: the visible flash.
"""
import json
import subprocess
import sys
import time

from PIL import Image

# The app's own background is (20,20,20) in the dark theme. A pixel that is
# much brighter than that belongs to the desktop wallpaper behind the window.
APP_BG = 30


def hyprctl(*args):
    return subprocess.run(['hyprctl', *args], capture_output=True, text=True).stdout


def app_rect():
    for c in json.loads(hyprctl('clients', '-j')):
        if c.get('class') == 'com.example.ecilaes':
            return tuple(c['at']), tuple(c['size'])
    return None


def resize(w, h):
    hyprctl('eval', """
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.resize({x = %d, y = %d, window = ws[i]}))
    break
  end
end""" % (w, h))


def probe(scrim):
    """Classify the probe area of a fresh screenshot."""
    subprocess.run(['grim', '/tmp/_flick.png'], capture_output=True)
    try:
        im = Image.open('/tmp/_flick.png').convert('RGB')
    except OSError:
        return None
    x, y, w, h = scrim
    crop = im.crop((x, y, x + w, y + h)).resize((40, 40))
    px = list(crop.getdata())
    blank = sum(1 for p in px if all(c < APP_BG for c in p))
    return round(100 * blank / len(px), 1)


def main():
    if app_rect() is None:
        print('FAIL: the ecilaes window is not mapped', file=sys.stderr)
        return 1

    # Float so the height is not pinned by the tiled layout.
    hyprctl('eval', """
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.float({window = ws[i]}))
    break
  end
end""")
    time.sleep(1)

    at, size = app_rect()
    # Probe the middle of the window's current footprint, small enough that
    # it stays inside the window across the resize.
    scrim = (at[0] + size[0] // 2 - 60, at[1] + size[1] // 2 - 60, 120, 120)

    print('probe rect:', scrim)
    print('--- before resize (steady state) ---')
    for _ in range(3):
        print('  blank=%.1f%%' % probe(scrim))

    for w, h in [(1900, 600), (700, 1700), (1900, 600), (700, 1700)]:
        resize(w, h)
        print('--- resize to %dx%d ---' % (w, h))
        for _ in range(8):
            v = probe(scrim)
            print('  blank=%.1f%%' % v)
    return 0


if __name__ == '__main__':
    sys.exit(main())
