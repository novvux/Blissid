#!/usr/bin/env bash
# Measure Blissid playback CPU/power over adb.
#
# Usage:
#   util/measure_playback.sh run <label> <seconds> [--manual] [--keep-playing]
#   util/measure_playback.sh snapshot <label>
#   util/measure_playback.sh trace <label> <seconds>
#
# Works while the phone is USB-connected to the PC:
#  * CPU time comes from /proc/<pid>/stat for com.novvux.blissid and media.swcodec, so it
#    does not depend on battery state.
#  * For batterystats only, the script temporarily runs `dumpsys battery unplug`
#    and restores with `dumpsys battery reset` on exit (set NO_FAKE_UNPLUG=1 to
#    disable). Battery mAh is unreliable while physically charging; compare CPU
#    ms and wakeups instead.
#
# Output goes to ./.measure/<label>-<timestamp>/.
set -euo pipefail

PKG=com.novvux.blissid
ACT=com.novvux.blissid/org.sunsetware.phocid.MainActivity
OUT_DIR="${OUT_DIR:-$PWD/.measure}"
SERIAL="${SERIAL:-}"
NO_FAKE_UNPLUG="${NO_FAKE_UNPLUG:-0}"

adb_() { adb ${SERIAL:+-s "$SERIAL"} "$@"; }
sh_() { adb_ shell "$@"; }
die() { echo "error: $*" >&2; exit 1; }

FAKED_UNPLUG=0
restore_battery() {
  if [ "$FAKED_UNPLUG" = "1" ]; then
    sh_ dumpsys battery reset >/dev/null 2>&1 || true
    FAKED_UNPLUG=0
    echo "battery state restored (dumpsys battery reset)" >&2
  fi
}
trap restore_battery EXIT

case "${1:-}" in
  snapshot) MODE=snapshot; LABEL="${2:-snap}"; SECONDS_TO_RUN=0; shift 2 || true ;;
  run)      MODE=run; LABEL="${2:?label}"; SECONDS_TO_RUN="${3:?seconds}"; shift 3; MANUAL=0; KEEP=0
            for a in "$@"; do case "$a" in --manual) MANUAL=1;; --keep-playing) KEEP=1;; *) die "unknown option $a";; esac; done ;;
  trace)    MODE=trace; LABEL="${2:?label}"; SECONDS_TO_RUN="${3:-30}"; shift 3 || true ;;
  *) sed -n '2,17p' "$0"; exit 1 ;;
esac

adb_ get-state >/dev/null 2>&1 || die "no adb device (set SERIAL=... if multiple)"
sh_ pm path "$PKG" >/dev/null 2>&1 || die "$PKG is not installed"

STAMP=$(date +%Y%m%d-%H%M%S)
RUN_DIR="$OUT_DIR/${LABEL}-${STAMP}"
mkdir -p "$RUN_DIR"

APP_UID=$(sh_ dumpsys package "$PKG" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -1)
[ -n "$APP_UID" ] || die "cannot determine UID for $PKG"

# --- CPU measurement (works regardless of charging) ---

proc_ticks() {
  local pid=$1 t
  [ -n "$pid" ] || { echo 0; return; }
  t=$(sh_ "cat /proc/$pid/stat" 2>/dev/null | awk '{ i=index($0,")"); s=substr($0,i+2); split(s,a," "); print a[12]+a[13] }' | tr -d '\r\n' || true)
  echo "${t:-0}"
}

cpu_split() {  # prints "app_ms swcodec_ms"
  local app=0 sw=0 p t
  for p in $(sh_ "pidof $PKG" 2>/dev/null | tr -d '\r'); do
    t=$(proc_ticks "$p"); app=$((app + t))
  done
  for p in $(sh_ "pidof media.swcodec" 2>/dev/null | tr -d '\r'); do
    t=$(proc_ticks "$p"); sw=$((sw + t))
  done
  echo "$((app * 10)) $((sw * 10))"   # USER_HZ=100 -> 10 ms per tick
}

threads_snapshot() {
  local dir=$1 p
  : > "$dir/threads_raw.txt"
  for p in $(sh_ "pidof $PKG; pidof media.swcodec" 2>/dev/null | tr -d '\r'); do
    sh_ "awk '{ i=index(\$0,\")\"); tid=substr(\$0,1,index(\$0,\" \")-1); c=substr(\$0,index(\$0,\"(\")+1,i-index(\$0,\"(\")-1); s=substr(\$0,i+2); split(s,a,\" \"); print \"$p|\" tid \"|\" c \"|\" (a[12]+a[13]) }' /proc/$p/task/*/stat 2>/dev/null" \
      | tr -d '\r' >> "$dir/threads_raw.txt" || true
  done
}

print_thread_deltas() {
  local before=$1 after=$2
  [ -s "$before" ] && [ -s "$after" ] || return 0
  awk -F'|' '
    NR==FNR { b[$1"|"$2]=$4; c[$1"|"$2]=$3; next }
    { k=$1"|"$2; d=$4-b[k]; if (d>0) { print (d*10) "|" $1 "|" c[k]; delete b[k] } }
  ' "$before" "$after" | sort -t'|' -k1,1rn | head -12 \
    | awk -F'|' '{ printf "  %6d ms  pid=%s comm=%s\n", $1, $2, $3 }'
}

ensure_battery_tracking() {
  local powered
  powered=$(sh_ dumpsys battery | grep -E "AC powered|USB powered|Wireless powered" | grep -c "true" || true)
  if [ "$powered" != "0" ]; then
    if [ "$NO_FAKE_UNPLUG" = "1" ]; then
      echo "note: phone is charging; CPU ms still works, batterystats will read 0." >&2
    else
      echo "phone is connected to power: faking 'unplug' for batterystats (restored on exit)." >&2
      echo "note: battery mAh is unreliable while physically charging; rely on CPU ms/wakeups." >&2
      sh_ dumpsys battery unplug >/dev/null 2>&1 || true
      FAKED_UNPLUG=1
      sleep 1
    fi
  fi
}

analysis_log_count() {
  sh_ logcat -d -s Phocid:D 2>/dev/null | grep -c "total=" | tr -d '\r' || true
}

start_playback() {
  sh_ logcat -c >/dev/null 2>&1 || true
  sh_ am start -n "$ACT" -a com.novvux.blissid.CONTINUE >/dev/null 2>&1 || true
  sleep 5
  sh_ input keyevent 223 >/dev/null 2>&1 || true   # KEYCODE_SLEEP
  sleep 2
}

snapshot() {
  local tag=$1 apppid swpid
  local dir="$RUN_DIR/$tag"
  mkdir -p "$dir"
  sh_ dumpsys battery           > "$dir/battery.txt"
  sh_ dumpsys batterystats --cpu > "$dir/cpu.txt"
  sh_ dumpsys batterystats --charged "$PKG" > "$dir/batterystats.txt" 2>/dev/null || true
  sh_ dumpsys media.audio_flinger > "$dir/audio_flinger.txt"
  sh_ dumpsys media.audio_flinger | grep -E "Output thread|OFFLOAD|OPUS|0x8000000|$APP_UID" \
      > "$dir/audio_summary.txt" || true
  sh_ dumpsys power | sed -n '/Wake Locks/,/^$/p' > "$dir/wakelocks.txt"
  sh_ dumpsys thermalservice | grep -iE "Temperature|status" | head -20 > "$dir/thermal.txt" || true
  apppid=$(sh_ pidof -s "$PKG" 2>/dev/null | tr -d '\r' || true)
  swpid=$(sh_ pidof -s media.swcodec 2>/dev/null | tr -d '\r' || true)
  {
    echo "== app pid=${apppid:-none} =="
    [ -n "$apppid" ] && sh_ top -H -b -n 1 -p "$apppid" || true
    echo "== media.swcodec pid=${swpid:-none} =="
    [ -n "$swpid" ] && sh_ top -H -b -n 1 -p "$swpid" || true
  } > "$dir/threads.txt" 2>&1
  threads_snapshot "$dir"
  sh_ cmd media_session list-sessions > "$dir/media_session.txt" 2>&1 || true
}

write_perfetto_config() {
  cat <<'CFG'
buffers: { size_kb: 16384 fill_policy: RING_BUFFER }
data_sources: {
  config {
    name: "linux.ftrace"
    ftrace_config {
      ftrace_events: "sched/sched_switch"
      ftrace_events: "sched/sched_waking"
      ftrace_events: "power/cpu_frequency"
      ftrace_events: "power/cpu_idle"
      ftrace_events: "power/suspend_resume"
      atrace_categories: "audio"
      atrace_categories: "sched"
      atrace_categories: "freq"
    }
  }
}
data_sources: {
  config { name: "linux.process_stats" proc_stats_config { scan_all_processes_on_start: true } }
}
CFG
}

case "$MODE" in
  snapshot)
    ensure_battery_tracking
    snapshot "$LABEL"
    echo "snapshot: $RUN_DIR/$LABEL"
    echo "cpu_ms (app, swcodec): $(cpu_split)"
    ;;

  trace)
    cfg_local="$RUN_DIR/perfetto.cfg"
    write_perfetto_config > "$cfg_local"
    cfg_dev="/data/misc/perfetto-configs/blissid-$$.cfg"
    out_dev="/data/misc/perfetto-traces/blissid-${LABEL}-$$.pb"
    adb_ push "$cfg_local" "$cfg_dev" >/dev/null
    echo "recording ${SECONDS_TO_RUN}s trace (start playback now; screen-off for background measurement)..."
    adb_ shell perfetto --txt -c "$cfg_dev" -o "$out_dev" -t "$((SECONDS_TO_RUN * 1000))" >/dev/null 2>&1 \
      || die "perfetto failed"
    adb_ pull "$out_dev" "$RUN_DIR/trace.pb" >/dev/null
    sh_ rm -f "$cfg_dev" "$out_dev" >/dev/null 2>&1 || true
    echo "trace: $RUN_DIR/trace.pb  (open at https://ui.perfetto.dev)"
    ;;

  run)
    ensure_battery_tracking
    if [ "$MANUAL" = "0" ]; then start_playback; fi
    snapshot before
    read before_app before_sw <<< "$(cpu_split)"
    before_analysis=$(analysis_log_count)
    sleep $((SECONDS_TO_RUN / 2))
    snapshot mid
    sleep $((SECONDS_TO_RUN - SECONDS_TO_RUN / 2))
    snapshot after
    if [ "$MANUAL" = "0" ] && [ "$KEEP" = "0" ]; then
      sh_ input keyevent 127 >/dev/null 2>&1 || true   # KEYCODE_MEDIA_PAUSE
    fi
    read after_app after_sw <<< "$(cpu_split)"
    after_analysis=$(analysis_log_count)
    sh_ logcat -d > "$RUN_DIR/logcat.txt" 2>/dev/null || true
    restore_battery

    delta_app=$((after_app - before_app))
    delta_sw=$((after_sw - before_sw))
    delta_analysis=$((after_analysis - before_analysis))
    {
      echo "label:               $LABEL"
      echo "duration:            ${SECONDS_TO_RUN}s"
      echo "app uid:             $APP_UID"
      echo "app CPU delta:       ${delta_app} ms"
      echo "media.swcodec CPU:   ${delta_sw} ms   (Opus software decoder lives here)"
      echo "combined CPU:        $((delta_app + delta_sw)) ms"
      echo "analysis log lines:  $delta_analysis  (expected 0 while playing)"
      echo
      echo "--- top threads by CPU over the run ---"
      print_thread_deltas "$RUN_DIR/before/threads_raw.txt" "$RUN_DIR/after/threads_raw.txt"
      echo
      echo "--- offload / codec log lines ---"
      grep -E "Audio offload|Opus offload|c2\.android\.opus\.decoder|C2SoftOpusDec" "$RUN_DIR/logcat.txt" 2>/dev/null | tail -10 || true
      echo
      echo "--- audio summary (after) ---"
      cat "$RUN_DIR/after/audio_summary.txt" 2>/dev/null || true
      echo
      echo "--- wakelocks (after) ---"
      cat "$RUN_DIR/after/wakelocks.txt" 2>/dev/null || true
    } | tee "$RUN_DIR/summary.txt"
    ;;
esac
