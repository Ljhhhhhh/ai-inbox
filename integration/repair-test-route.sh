#!/bin/bash
# Optional fault-harness recovery when the isolated Android app reverts to its default server address.
# The mapping is confined to the emulator created by launch-candidate.sh.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
run=${1:?Pass the isolated launch directory}
[[ "$run" = /tmp/shiye-candidate.* && -f "$run/avd/candidate.ini" ]]
process=$(ps -ww -p "$(cat "$run/emulator.pid")" -o command=)
[[ "$process" = *' -avd candidate -port 5582 '* ]]
adb=("$root/android/.tooling/sdk/platform-tools/adb" -P 5053 -s emulator-5582)
"${adb[@]}" root
"${adb[@]}" wait-for-device
"${adb[@]}" shell iptables -t nat -A OUTPUT -d 10.0.2.2/32 -p tcp --dport 18741 -j DNAT --to-destination 10.0.2.2:18944
