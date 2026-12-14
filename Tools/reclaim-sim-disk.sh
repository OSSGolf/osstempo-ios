#!/bin/sh
# reclaim-sim-disk.sh — report (and optionally reclaim) simulator disk backlog.
# =============================================================================
# Two things accumulate outside any single project and are never cleaned up by
# Xcode:
#
#   1. ~/Library/Logs/CoreSimulator/<UDID>/ — one directory per simulator device
#      that has ever existed. Deleting a device does NOT delete its logs, so
#      these outlive the devices by years.
#   2. The data directory of whichever device you run tests against, which grows
#      on every boot (see Tools/test.sh for the measurements and why).
#
# DRY RUN BY DEFAULT. Nothing is deleted unless you pass --apply.
#
#   Tools/reclaim-sim-disk.sh            # report only
#   Tools/reclaim-sim-disk.sh --apply    # delete orphaned logs
#   Tools/reclaim-sim-disk.sh --apply --erase-devices   # also erase over-cap devices
#
# `--erase-devices` wipes a simulator's apps, settings and data. That is routine
# for a test device and is the same thing as Xcode's "Erase All Content and
# Settings", but do not point it at a simulator whose state you care about.
set -eu

APPLY=0; ERASE=0; CAP_MB=${CAP_MB:-4096}   # a booted+used device floors around 2 GB
for a in "$@"; do
  case $a in
    --apply) APPLY=1 ;;
    --erase-devices) ERASE=1 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

logs="$HOME/Library/Logs/CoreSimulator"
devs="$HOME/Library/Developer/CoreSimulator/Devices"

live=$(xcrun simctl list devices -j 2>/dev/null \
  | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | sort -u)

# --- 1. log directories whose device no longer exists ---------------------------------
orphans=$(mktemp); trap 'rm -f "$orphans"' EXIT INT TERM
for d in "$logs"/*/; do
  [ -d "$d" ] || continue
  n=$(basename "$d")
  case "$n" in
    [0-9A-F]*-[0-9A-F]*-*) printf '%s' "$live" | grep -q "$n" || printf '%s\n' "$d" >> "$orphans" ;;
  esac
done
count=$(wc -l < "$orphans" | tr -d ' ')
size=0
[ "$count" -gt 0 ] && size=$(xargs -I{} du -sk {} < "$orphans" 2>/dev/null | awk '{s+=$1} END {print s+0}')
printf 'orphaned device log directories: %s  (%s MB)\n' "$count" "$((size / 1024))"

if [ "$count" -gt 0 ] && [ "$APPLY" = "1" ]; then
  # Delete the directory only, never the shared CoreSimulator.log files alongside it.
  xargs -I{} rm -rf {} < "$orphans"
  printf '  deleted — reclaimed %s MB\n' "$((size / 1024))"
elif [ "$count" -gt 0 ]; then
  printf '  (dry run — pass --apply to delete)\n'
fi

# --- 2. device data over the cap ------------------------------------------------------
printf '\ndevice data over %s MB:\n' "$CAP_MB"
found=0
xcrun simctl list devices available -j \
  | python3 -c "
import json,sys
d = json.load(sys.stdin)['devices']
for runtime, items in d.items():
    for x in items:
        print(x['udid'], x['name'])
" | while read -r udid name; do
  kb=$(du -sk "$devs/$udid" 2>/dev/null | cut -f1) || continue
  [ -n "${kb:-}" ] || continue
  mb=$((kb / 1024))
  [ "$mb" -gt "$CAP_MB" ] || continue
  found=1
  printf '  %-22s %5s MB  %s\n' "$name" "$mb" "$udid"
  if [ "$APPLY" = "1" ] && [ "$ERASE" = "1" ]; then
    xcrun simctl shutdown "$udid" 2>/dev/null || true
    xcrun simctl erase "$udid"
    printf '    erased -> %s MB\n' "$(($(du -sk "$devs/$udid" | cut -f1) / 1024))"
  fi
done
[ "$APPLY" = "1" ] && [ "$ERASE" = "0" ] && printf '  (not erased — pass --erase-devices too)\n'
exit 0
