#!/usr/bin/env python3
"""Detect a stale, mis-sized subsurface during a window resize.

On Wayland, Flutter renders into a subsurface that is a child of the GTK
window. If the subsurface lags the toplevel during a resize, the compositor
shows the *old* surface: the app content stops short of the window's edge and
the wallpaper shows through the gap. The window is the right size, but its
content is not - which is exactly what a user perceives as a flicker.

The probe therefore samples a thin strip along the right and bottom edge of
the window *as Hyprland reports it* and measures how much of that strip is
still the desktop wallpaper instead of app content. A strip that is mostly
wallpaper means the subsurface had not caught up.

Usage: flicker_edge_probe.py [seconds_per_size]
"""
import json
import subprocess
import sys
import time

from PIL import Image

STRIP = 12  # width of the edge strip, in pixels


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


def edge_gap():
    """Fraction of the window's right/bottom edge that shows the desktop."""
    r = app_rect()
    if r is None:
        return None
    at, size = r
    x, y = at
    w, h = size
    subprocess.run(['grim', '/tmp/_edge.png'], capture_output=True)
    try:
        im = Image.open('/tmp/_edge.png').convert('RGB')
    except OSError:
        return None
    im = im.crop((0, 0, im.width, im.height))
    # The desktop wallpaper is bright blue/teal; the app background is dark.
    def wallpaper_frac(box):
        strip = im.crop(box)
        px = list(strip.getdata())
        if not px:
            return 0.0
        bright = sum(1 for p in px if p[2] > 90 and p[2] > p[0] + 30)
        return 100.0 * bright / len(px)

    right = wallpaper_frac((x + w - STRIP, y, x + w, y + h))
    bottom = wallpaper_frac((x, y + h - STRIP, x + w, y + h))
    return round(right, 1), round(bottom, 1)


def main():
    dwell = float(sys.argv[1]) if len(sys.argv) > 1 else 0.12
    if app_rect() is None:
        print('FAIL: the ecilaes window is not mapped', file=sys.stderr)
        return 1

    hyprctl('eval', """
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.float({window = ws[i]}))
    break
  end
end""")
    time.sleep(1)

    print('--- steady state ---')
    for _ in range(3):
        print('  right/bottom wallpaper %%: %s' % (edge_gap(),))

    for w, h in [(1900, 600), (700, 1700), (1900, 600), (700, 1700)]:
        resize(w, h)
        time.sleep(dwell)
        print('--- resize to %dx%d (after %.2fs) ---' % (w, h, dwell))
        print('  right/bottom wallpaper %%: %s' % (edge_gap(),))
        time.sleep(1.0)
        print('  settled right/bottom wallpaper %%: %s' % (edge_gap(),))
    return 0


if __name__ == '__main__':
    sys.exit(main())
