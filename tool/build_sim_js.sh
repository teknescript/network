#!/bin/sh
# Compiles the server verifier to JS (dart2js: ints are doubles, bitwise ops
# are 32-bit; that is what the parity run checks). Output is gitignored.
set -e
cd "$(dirname "$0")/.."
mkdir -p build
dart compile js -O3 --no-source-maps -o build/sim.js \
  packages/network_content/bin/verify_js.dart
rm -f build/sim.js.deps
echo "build/sim.js: $(wc -c < build/sim.js) bytes"
