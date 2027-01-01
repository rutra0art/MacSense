#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/MacSense.app"
case "${1:-}" in
  --test) ./build.sh; MS_RENDER=1 ./selftest.sh; exit ;;
  ""|--verify|--logs|--debug|--telemetry) ;;
  *) echo "Use --test, --verify, --logs, --debug or --telemetry"; exit 2 ;;
esac
if pgrep -x MacSense >/dev/null; then
    echo 'Завершите запущенную MacSense через ⌘Q, чтобы сохранить журнал перед сменой сборки.' >&2
    exit 1
fi
./build.sh
if [[ "${1:-}" == --debug ]]; then exec xcrun lldb "$app/Contents/MacOS/MacSense"; fi
/usr/bin/open "$app"
case "${1:-}" in
  --verify) sleep 2; pgrep -x MacSense ;;
  --logs|--telemetry) /usr/bin/log stream --info --predicate 'process == "MacSense"' ;;
esac
