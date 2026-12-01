#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Records real .mov screen recordings of Option E sidebar open/close transitions
# (D-1199 Step 1) outside the XCUITest App Sandbox using /usr/sbin/screencapture -v.
set -euo pipefail

APP_PATH="${1:?usage: record-d1199-step1.sh <Cassini.app> <output-dir>}"
OUT_DIR="${2:?usage: record-d1199-step1.sh <Cassini.app> <output-dir>}"
mkdir -p "$OUT_DIR"

APP_BIN="$APP_PATH/Contents/MacOS/Cassini"
if [[ ! -x "$APP_BIN" ]]; then
  echo "Cassini binary not found at $APP_BIN" >&2
  exit 1
fi

record_case() {
  local name="$1"
  local size="$2"
  local dark="$3"
  local mode="$4"
  local out_mov="$OUT_DIR/${name}.mov"
  local defaults_id="step1-${name}-$$"

  pkill -x Cassini 2>/dev/null || true
  sleep 0.3

  local args=(
    -CassiniDefaultsID "$defaults_id"
    -CassiniWindowSize "$size"
    -CassiniScreenshotDark "$dark"
    -CassiniFixtureActivity none
  )
  if [[ "$mode" == "rec" ]]; then
    args+=(
      --fixture-library-recording
      -CassiniSeedRecordingFixture YES
      -CassiniConsentAllowed YES
      -CassiniDiskFree 21474836480
      -CassiniDiskTotal 107374182400
    )
  else
    args+=(
      --fixture-library
      -CassiniScreenshot meeting
      -CassiniFixture main
    )
  fi

  "$APP_BIN" "${args[@]}" >/dev/null 2>&1 &
  local app_pid=$!

  # Wait for window bounds using System Events matched by unix id (process name is "Cassini talk").
  local bounds=""
  for _ in $(seq 1 20); do
    bounds=$(osascript -e "
      tell application \"System Events\"
        set procs to (every process whose unix id is ${app_pid})
        if (count of procs) > 0 then
          set p to item 1 of procs
          set frontmost of p to true
          if (count of windows of p) > 0 then
            set pos to position of window 1 of p
            set sz to size of window 1 of p
            return (item 1 of pos as text) & \",\" & (item 2 of pos as text) & \",\" & (item 1 of sz as text) & \",\" & (item 2 of sz as text)
          end if
        end if
      end tell
    " 2>/dev/null || true)
    if [[ -n "$bounds" ]]; then
      break
    fi
    sleep 0.3
  done

  if [[ "$mode" == "rec" ]]; then
    osascript -e "tell application \"System Events\" to tell (first process whose unix id is ${app_pid}) to keystroke \"r\" using {command down}" 2>/dev/null || true
    sleep 1.0
    osascript -e "tell application \"System Events\" to tell (first process whose unix id is ${app_pid}) to key code 36" 2>/dev/null || true
    sleep 1.0
  else
    sleep 0.5
  fi

  local cap_args=(-v -x -V 3.5)
  if [[ -n "$bounds" ]]; then
    cap_args=(-v -x -R "$bounds" -V 3.5)
  fi

  # Start screencapture BEFORE toggling the sidebar so the entire slide is captured.
  /usr/sbin/screencapture "${cap_args[@]}" "$out_mov" 2>&1 &
  local cap_pid=$!
  sleep 0.45
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is ${app_pid}) to keystroke \"s\" using {command down, control down}" 2>/dev/null || true
  sleep 1.35
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is ${app_pid}) to keystroke \"s\" using {command down, control down}" 2>/dev/null || true
  wait "$cap_pid" || true

  kill "$app_pid" 2>/dev/null || true
  wait "$app_pid" 2>/dev/null || true
  if [[ -s "$out_mov" ]]; then
    echo "Recorded $out_mov ($(stat -f%z "$out_mov") bytes, bounds=${bounds:-fullscreen})"
  else
    echo "WARN: $out_mov missing or empty (bounds=${bounds:-fullscreen})" >&2
  fi
}

for dark_flag in NO YES; do
  scheme="light"
  [[ "$dark_flag" == "YES" ]] && scheme="dark"
  for size in 1120x720 900x720 560x720; do
    record_case "d1199-step1-option-e-idle-${size}-${scheme}" "$size" "$dark_flag" "idle"
  done
  for size in 1120x720 900x720; do
    record_case "d1199-step1-option-e-rec-${size}-${scheme}" "$size" "$dark_flag" "rec"
  done
done
