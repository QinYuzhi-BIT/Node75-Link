#!/bin/zsh
# Read-only. Print aggregate counts only. No UUID, address, or raw event.
set -euo pipefail
duration=${1:-10m}
if [[ ! "$duration" =~ '^[1-9][0-9]?[0-9]?m$' || $# -gt 1 ]]; then
    echo 'Usage: ./Tools/check-link.sh [10m]' >&2
    exit 2
fi
/usr/bin/log show --style compact --last "$duration" --predicate \
    'process == "bluetoothd" AND eventMessage CONTAINS "Node 75 HP-1" AND (eventMessage BEGINSWITH "Device disconnected" OR eventMessage BEGINSWITH "Device ready" OR eventMessage CONTAINS "current ")' |
awk '
/Device disconnected -/ && /devicename: Node 75 HP-1,/ { disconnected++; next }
/Device ready -/ && /devicename: Node 75 HP-1,/ { ready++; next }
/LE HID "Node 75 HP-1" current/ {
    if (match($0, /[0-9.]+ ms latency\([0-9]+\)/)) {
        timing=substr($0, RSTART, RLENGTH)
        changes++
    }
}
END {
    printf "Disconnected: %d   Ready: %d   Parameter events: %d\n", disconnected, ready, changes
    if (changes) print "Last parameter event: " timing
    if (!changes && !ready && !disconnected) print "No matching events. This alone cannot confirm the connection."
}'
