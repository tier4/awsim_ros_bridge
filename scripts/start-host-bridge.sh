#!/usr/bin/env bash
# ホスト（Jazzy）側 zenoh bridge router を起動
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(dirname "${BASH_SOURCE[0]}")")" && pwd)"
CONFIG="${SCRIPT_DIR}/config/bridge.json5"
ROS_DOMAIN_ID="${ROS_DOMAIN_ID:-0}"
LISTEN_PORT="${ZENOH_LISTEN_PORT:-7447}"
REST_PORT="${ZENOH_REST_PORT:-8001}"

if [[ ! -f "${CONFIG}" ]]; then
  echo "[start-host-bridge] ERROR: 設定ファイルが見つかりません: ${CONFIG}" >&2
  exit 1
fi

if ! command -v zenoh-bridge-ros2dds >/dev/null 2>&1; then
  echo "[start-host-bridge] ERROR: zenoh-bridge-ros2dds が見つかりません（./setup.sh を実行）" >&2
  exit 1
fi

if [[ -f /opt/ros/jazzy/setup.bash ]]; then
  # ROS setup.bash は nounset 下で未定義変数を参照するため一時的に無効化
  set +u
  # shellcheck source=/dev/null
  source /opt/ros/jazzy/setup.bash
  set -u
fi

cd "${SCRIPT_DIR}"

echo "[start-host-bridge] ROS_DOMAIN_ID=${ROS_DOMAIN_ID} mode=router listen=tcp/127.0.0.1:${LISTEN_PORT}"
exec zenoh-bridge-ros2dds \
  -d "${ROS_DOMAIN_ID}" \
  --listen "tcp/127.0.0.1:${LISTEN_PORT}" \
  --no-multicast-scouting \
  --ros-localhost-only \
  --namespace / \
  -c "${CONFIG}" \
  --rest-http-port "${REST_PORT}" \
  router
