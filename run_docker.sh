#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <AWSIM directory path>"
  exit 1
fi

AWSIM_DIR="$1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_NAME="awsim-zenoh:latest"

if [[ ! -d "${AWSIM_DIR}" ]]; then
  echo "ERROR: AWSIM ディレクトリが見つかりません: ${AWSIM_DIR}" >&2
  exit 1
fi

if ! docker info >/dev/null 2>&1; then
  echo "ERROR: docker が使えません。./setup.sh を実行するか、再起動後に再試行してください。" >&2
  exit 1
fi

if ! docker image inspect "${IMAGE_NAME}" >/dev/null 2>&1; then
  echo "ERROR: Docker イメージ ${IMAGE_NAME} がありません。./setup.sh を実行してください。" >&2
  exit 1
fi

if command -v xhost >/dev/null 2>&1; then
  xhost +local:root >/dev/null
fi

docker run -it --rm \
  --gpus all \
  --network host \
  --ipc=host \
  -e ROS_DOMAIN_ID=11 \
  -e ROS_LOCALHOST_ONLY=1 \
  -e DISPLAY="${DISPLAY:-}" \
  -v "${HOME}/.Xauthority:/root/.Xauthority" \
  -v /tmp/.X11-unix:/tmp/.X11-unix \
  -v "${SCRIPT_DIR}/config:/config:ro" \
  -v "${SCRIPT_DIR}/scripts:/scripts:ro" \
  -v "${AWSIM_DIR}:/awsim:ro" \
  -w /awsim \
  "${IMAGE_NAME}"
