#!/bin/sh
# Compiles the golden replay to JS (dart2js: ints are doubles, bitwise ops
# are 32-bit; that is what the parity run checks). Output is gitignored.
set -e
cd "$(dirname "$0")/.."
mkdir -p build
dart compile js -O2 --no-source-maps -o build/parity.js \
  packages/network_content/bin/parity_js.dart
rm -f build/parity.js.deps
echo "build/parity.js: $(wc -c < build/parity.js) bytes"
