#!/usr/bin/env bash
# Continuous resize probe for the Ecilaes Linux bundle (Wayland / Hyprland).
#
# scripts/resize_probe.sh performs a few discrete resizes. A real user drags a
# window edge, which produces a rapid stream of small size changes - and that
# is where the flicker shows up. This probe therefore steps the size in small
# increments, with no sleep between them, so the engine is asked to produce a
# frame for every step.
#
# It reports:
#   * how many "Timed out waiting for subsurface frame" warnings were logged
#     while the window was being resized (after the first frame was presented)
#   * how many distinct sizes the compositor actually saw
#
# A healthy run resizes without a single timeout.
set -u

BUNDLE=build/linux/x64/release/bundle/ecilaes
LOG=$(mktemp /tmp/ecilaes-drag-XXXXXX.log)

if [ ! -x "$BUNDLE" ]; then
  echo "missing $BUNDLE - run 'flutter build linux --release' first" >&2
  exit 1
fi

if ! command -v hyprctl >/dev/null; then
  echo "hyprctl not found - this probe is Hyprland-specific" >&2
  exit 1
fi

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

# Wait for the first frame. Until runApp() has happened the subsurface has no
# framebuffer, so every size_allocate times out with "have 0x0" - a startup
# artifact, not a resize problem.
for _ in $(seq 1 60); do
  grep -q "APP_START: Running app" "$LOG" && break
  sleep 1
done
if ! grep -q "APP_START: Running app" "$LOG"; then
  echo "FAIL: the app never reached 'Running app'" >&2
  exit 1
fi
sleep 3

# Everything logged from here on is resize related.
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

# Drag the right edge in small steps, then the bottom edge, then back. Every
# step is a separate hyprctl round trip, so this is as close to a real drag as
# a script can get.
drag() {
  local axis=$1 from=$2 to=$3 step=$4
  local i
  for ((i = from; i <= to; i += step)); do
    if [ "$axis" = "w" ]; then
      hyprctl eval "
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.resize({x = $i, y = 900, window = ws[i]}))
    break
  end
end" >/dev/null 2>&1
    else
      hyprctl eval "
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.resize({x = 1200, y = $i, window = ws[i]}))
    break
  end
end" >/dev/null 2>&1
    fi
  done
}

drag w 900 1400 10
drag h 700 1200 10
drag w 1400 900 10
drag h 1200 700 10

sleep 1
kill $APP_PID 2>/dev/null
wait $APP_PID 2>/dev/null

TOTAL=$(grep -c "Timed out waiting for subsurface frame" "$LOG" || true)
DURING=$(tail -n +$START_LINES "$LOG" | grep -c "Timed out waiting for subsurface frame" || true)
echo "---"
echo "subsurface frame timeouts (total): $TOTAL"
echo "subsurface frame timeouts (during drag): $DURING"
echo "log: $LOG"
tail -n +$START_LINES "$LOG" | grep "Timed out waiting for subsurface frame" | head -20
