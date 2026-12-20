#!/bin/bash
set -euo pipefail
output="$1"
aiff="${output%.m4a}.aiff"
/usr/bin/say -v Tingting -o "$aiff" '夜班交接，请核对负责人和复查时间。'
/usr/bin/afconvert -f m4af -d aac "$aiff" "$output"
