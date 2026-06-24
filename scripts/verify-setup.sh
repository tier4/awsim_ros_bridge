#!/usr/bin/env bash
# セットアップ結果の検証（不足時は Docker イメージをビルド）
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(dirname "${BASH_SOURCE[0]}")")" && pwd)"
IMAGE_NAME="awsim-zenoh:latest"
DOCKERFILE="${SCRIPT_DIR}/docker/Dockerfile"

ok=0
warn=0
fail=0

pass() { echo "[verify] OK   $*"; ok=$((ok + 1)); }
note() { echo "[verify] NOTE $*"; warn=$((warn + 1)); }
err()  { echo "[verify] FAIL $*" >&2; fail=$((fail + 1)); }

docker_usable() {
  command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1
}

build_image_if_needed() {
  if ! docker_usable; then
    return 1
  fi

  if docker image inspect "${IMAGE_NAME}" >/dev/null 2>&1; then
    return 0
  fi

  if [[ ! -f "${DOCKERFILE}" ]]; then
    err "Dockerfile が見つかりません: ${DOCKERFILE}"
    return 1
  fi

  echo "[verify] Docker イメージ ${IMAGE_NAME} をビルドします..."
  if ! docker build -f "${DOCKERFILE}" -t "${IMAGE_NAME}" "${SCRIPT_DIR}"; then
    err "Docker イメージ ${IMAGE_NAME} のビルドに失敗しました"
    return 1
  fi
  echo "[verify] Docker イメージのビルドが完了しました"
  return 0
}

echo "========================================"
echo " awsim_ros_bridge 環境検証"
echo "========================================"

if [[ -f /etc/os-release ]]; then
  # shellcheck source=/dev/null
  source /etc/os-release
  if [[ "${VERSION_ID:-}" == "24.04" ]]; then
    pass "Ubuntu 24.04"
  else
    note "Ubuntu ${VERSION_ID:-unknown}（24.04 推奨）"
  fi
fi

if command -v zenoh-bridge-ros2dds >/dev/null 2>&1; then
  pass "zenoh-bridge-ros2dds: $(command -v zenoh-bridge-ros2dds)"
else
  err "zenoh-bridge-ros2dds が見つかりません（./setup.sh を実行）"
fi

if command -v docker >/dev/null 2>&1; then
  pass "docker: $(docker --version)"
else
  err "docker が見つかりません（./setup.sh を実行）"
fi

if command -v docker >/dev/null 2>&1; then
  if docker_usable; then
    pass "docker info（sudo 不要）"
    build_image_if_needed || true
  else
    err "docker info に失敗（docker グループ未反映 → 再起動後に再実行）"
  fi
fi

if command -v nvidia-smi >/dev/null 2>&1; then
  if dpkg -l nvidia-container-toolkit >/dev/null 2>&1; then
    pass "nvidia-container-toolkit インストール済み"
  else
    note "nvidia-smi はあるが nvidia-container-toolkit 未インストール"
  fi
else
  note "nvidia-smi なし（GPU 不要環境では問題なし）"
fi

if docker_usable; then
  if docker image inspect "${IMAGE_NAME}" >/dev/null 2>&1; then
    pass "Docker イメージ ${IMAGE_NAME}"
  else
    err "Docker イメージ ${IMAGE_NAME} のビルドに失敗しました"
  fi
fi

if [[ -f /opt/ros/jazzy/setup.bash ]]; then
  pass "ROS 2 Jazzy"
else
  note "ROS 2 Jazzy 未検出（Autoware 環境構築後に利用）"
fi

if [[ -f "${SCRIPT_DIR}/config/bridge.json5" ]]; then
  pass "bridge 設定: ${SCRIPT_DIR}/config/bridge.json5"
else
  err "config/bridge.json5 が見つかりません"
fi

echo "----------------------------------------"
echo "結果: OK=${ok} NOTE=${warn} FAIL=${fail}"

if [[ "${fail}" -gt 0 ]]; then
  exit 1
fi
