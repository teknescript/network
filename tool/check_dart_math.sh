#!/usr/bin/env bash
# Rules must be identical in Dart and JS: dart:math is allowed only as
# `import "dart:math" as math;` and only `math.sqrt` may be used.
set -u
dir="${1:-packages/network_sim/lib}"
bad=0
if grep -rnE "^import ['\"]dart:math['\"]" "$dir" | grep -vE "['\"] as math;$"; then
  echo "dart:math must be imported 'as math' with nothing else"
  bad=1
fi
found=$(grep -rhE "\bmath\.[A-Za-z_]+" "$dir" | grep -vE "^\s*//" |
  grep -oE "\bmath\.[A-Za-z_]+" | grep -vx "math.sqrt" | sort -u)
if [ -n "$found" ]; then
  echo "only math.sqrt is allowed, found: $found"
  bad=1
fi
exit $bad
