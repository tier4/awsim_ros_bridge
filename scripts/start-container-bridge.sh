#!/usr/bin/env bash
# コンテナ（Humble）側 zenoh bridge peer を起動
# run_docker.sh で起動したコンテナ内で実行する。
set -euo pipefail

CONFIG="/config/bridge.json5"
ROS_DOMAIN_ID="${ROS_DOMAIN_ID:-11}"
CONNECT_ADDR="${ZENOH_CONNECT_ADDR:-tcp/127.0.0.1:7447}"
LISTEN_ADDR="${ZENOH_LISTEN_ADDR:-tcp/127.0.0.1:0}"

if [[ ! -f "${CONFIG}" ]]; then
  echo "[start-container-bridge] ERROR: 設定ファイルが見つかりません: ${CONFIG}" >&2
  exit 1
fi

if ! command -v zenoh-bridge-ros2dds >/dev/null 2>&1; then
  echo "[start-container-bridge] ERROR: zenoh-bridge-ros2dds が見つかりません" >&2
  exit 1
fi

if [[ -f /opt/ros/humble/setup.bash ]]; then
  # ROS setup.bash は nounset 下で未定義変数を参照するため一時的に無効化
  set +u
  # shellcheck source=/dev/null
  source /opt/ros/humble/setup.bash
  set -u
fi

echo "[start-container-bridge] ROS_DOMAIN_ID=${ROS_DOMAIN_ID} mode=peer connect=${CONNECT_ADDR} listen=${LISTEN_ADDR}"
exec zenoh-bridge-ros2dds \
  -d "${ROS_DOMAIN_ID}" \
  --connect "${CONNECT_ADDR}" \
  --listen "${LISTEN_ADDR}" \
  --no-multicast-scouting \
  --ros-localhost-only \
  --namespace / \
  -c "${CONFIG}" \
  peer
