#!/usr/bin/env bash
# Resize-flicker probe for the Ecilaes Linux bundle (Wayland / Hyprland).
#
# Launches the app, drags the window through a series of resizes, and reports
# how many times the engine logged "Timed out waiting for subsurface frame".
# Each timeout means the GTK thread was blocked for 100ms waiting on a frame
# the engine had not produced yet -> the subsurface showed a stale surface.
#
# Wayland has no equivalent of xdotool's windowsize, and xdotool only sees
# XWayland clients, so the resizes go through Hyprland's Lua API:
#   hyprctl eval "hl.dispatch(hl.dsp.window.resize({x=W, y=H, window=ws[i]}))"
#
# Two Hyprland details matter:
#   * A dispatcher object cannot be called directly - it has to go through
#     hl.dispatch().
#   * In a tiled layout Hyprland pins the height, so the window is floated
#     first; otherwise the height never actually changes.
set -u

BUNDLE=build/linux/x64/release/bundle/ecilaes
LOG=$(mktemp /tmp/ecilaes-resize-XXXXXX.log)

if [ ! -x "$BUNDLE" ]; then
  echo "missing $BUNDLE - run 'flutter build linux --release' first" >&2
  exit 1
fi

if ! command -v hyprctl >/dev/null; then
  echo "hyprctl not found - this probe is Hyprland-specific" >&2
  exit 1
fi

# Size of the ecilaes window, as Hyprland reports it.
app_size() {
  hyprctl clients | awk '
    /^Window / { addr = $2 }
    /^\tclass:/ { cls = $2 }
    /^\tsize:/ { if (addr == "55f403c12ea0" || cls == "com.example.ecilaes") { print $2; exit } }
  '
}

"$BUNDLE" >"$LOG" 2>&1 &
APP_PID=$!
trap 'kill $APP_PID 2>/dev/null' EXIT

for _ in $(seq 1 40); do
  hyprctl clients | grep -q "com.example.ecilaes" && break
  sleep 0.5
done

if ! hyprctl clients | grep -q "com.example.ecilaes"; then
  echo "FAIL: the ecilaes window never mapped" >&2
  exit 1
fi

echo "initial size: $(app_size)"

# Wait for the first frame to be presented before resizing.
#
# The app delays runApp() until its startup work finishes (YouTube datasource
# init, audio service, library scan), which can take many seconds. Until the
# first frame is presented the subsurface has no framebuffer, so every
# size_allocate blocks for the full 100ms and logs "have 0x0". Those timeouts
# are a startup artifact, not a resize problem, so the probe must not count
# them.
for _ in $(seq 1 60); do
  if grep -q "APP_START: Running app" "$LOG"; then
    break
  fi
  sleep 1
done
if ! grep -q "APP_START: Running app" "$LOG"; then
  echo "FAIL: the app never reached 'Running app'" >&2
  exit 1
fi
# Give the engine a moment to present that first frame.
sleep 3

# Let startup settle so the initial configure round-trips do not count.
START_LINES=$(wc -l <"$LOG")

# Float the window so the height is not pinned by the tiled layout.
hyprctl eval "
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.float({window = ws[i]}))
    break
  end
end" >/dev/null 2>&1
sleep 1

resize_to() {
  local want_w=$1 want_h=$2
  hyprctl eval "
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.resize({x = $want_w, y = $want_h, window = ws[i]}))
    break
  end
end" >/dev/null 2>&1
  sleep 0.6
  local now
  now=$(app_size)
  if [ "$now" != "${want_w},${want_h}" ]; then
    echo "  (requested ${want_w}x${want_h}, got $now)" >&2
  fi
}

for size in 1600x900 900x1400 1400x700 800x1200 1920x1080 600x1600; do
  resize_to "${size%x*}" "${size#*x}"
  sleep 0.2
done

sleep 1
kill $APP_PID 2>/dev/null
wait $APP_PID 2>/dev/null

TOTAL=$(grep -c "Timed out waiting for subsurface frame" "$LOG" || true)
DURING=$(tail -n +$START_LINES "$LOG" | grep -c "Timed out waiting for subsurface frame" || true)
echo "---"
echo "subsurface frame timeouts (total): $TOTAL"
echo "subsurface frame timeouts (during resize): $DURING"
echo "log: $LOG"
grep "Timed out waiting for subsurface frame" "$LOG" | head -10
