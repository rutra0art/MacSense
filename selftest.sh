#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="${1:-$PWD/build/MacSense.app}"
mkdir -p build
MS_QA="$(mktemp -d "$PWD/build/qa.XXXXXX")"
export MS_QA
"$APP/Contents/MacOS/MacSense" --self-test
