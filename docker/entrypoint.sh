#!/bin/bash
set -e
source /opt/ros/humble/setup.bash
export PYTHONPATH="/app${PYTHONPATH:+:$PYTHONPATH}"

if [[ "${BRIDGE_ENABLE}" == "1" && -f "${BRIDGE_CONFIG}" ]]; then
  echo "[entrypoint] starting humble_tap (config=${BRIDGE_CONFIG})"
  python3 -m bridge.humble_tap &
  _hpid=$!
  echo "[entrypoint] humble_tap pid=${_hpid}"
  # リレー未起動時の接続失敗は tap 側でリトライ
else
  echo "[entrypoint] BRIDGE_ENABLE!=1 または BRIDGE_CONFIG なし: humble_tap を起動しません"
fi

if [[ $# -gt 0 ]]; then
  exec "$@"
else
  exec bash
fi
