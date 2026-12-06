#!/usr/bin/env bash
# Aggressive resize probe for the Ecilaes Linux bundle (Wayland / Hyprland).
#
# scripts/resize_probe.sh steps the window through a handful of discrete
# sizes and scripts/resize_drag_probe.sh drags an edge in small increments.
# Both are gentle. This probe is deliberately harsh: it jumps between large
# sizes with no pause, so the engine is asked for a frame at a size it is
# nowhere near ready to produce. That is the situation a fast window drag
# creates, and it is where the engine stops keeping up with the resize.
#
# It reports the number of "Timed out waiting for subsurface frame" warnings
# logged while the window was being resized (after the first frame).
set -u

BUNDLE=build/linux/x64/release/bundle/ecilaes
LOG=$(mktemp /tmp/ecilaes-hard-XXXXXX.log)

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

# Alternate between a wide/short and a narrow/tall size with no pause. Each
# jump is a full-frame layout change in Flutter.
for _ in $(seq 1 12); do
  for size in 1900x600 700x1700; do
    hyprctl eval "
local ws = hl.get_windows()
for i = 1, #ws do
  if ws[i].class == 'com.example.ecilaes' then
    hl.dispatch(hl.dsp.window.resize({x = ${size%x*}, y = ${size#*x}, window = ws[i]}))
    break
  end
end" >/dev/null 2>&1
  done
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
tail -n +$START_LINES "$LOG" | grep "Timed out waiting for subsurface frame" | head -30
