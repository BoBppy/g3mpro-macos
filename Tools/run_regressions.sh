#!/bin/zsh
set -euo pipefail

ROOT=${0:A:h:h}
HIDAPI_PREFIX=${HIDAPI_PREFIX:-$(brew --prefix hidapi)}
export HIDAPI_PREFIX
export MACOSX_DEPLOYMENT_TARGET=26.0

cd "$ROOT"
swift run G3MCoreRegression

OUTPUT="$ROOT/.build/regressions/test_stage_monitor_mock"
mkdir -p "${OUTPUT:h}"
xcrun clang \
  -std=c11 -Wall -Wextra -Wpedantic \
  -I"$HIDAPI_PREFIX/include" \
  -I"$ROOT/Sources/CHIDBridge/include" \
  "$ROOT/Tests/CHIDBridgeRegression/main.c" \
  -framework IOKit \
  -o "$OUTPUT"
"$OUTPUT"

swift format lint --recursive Sources Tests
