#!/usr/bin/env bash
# AWSIM ROS Bridge セットアップ
#
# 使い方: cd awsim_ros_bridge && ./setup.sh [OPTIONS]
#
# 対話モード（既定）で各コンポーネントのインストール可否を確認します。
# 非対話モード (-y) では検出結果に基づき自動判断します。
#
# オプション（CLI で対話結果を上書き）:
#   --skip-docker    Docker / nvidia-container-toolkit のインストールをスキップ
#   --skip-zenoh     ホスト側 zenoh-bridge-ros2dds のインストールをスキップ
#   --rebuild        Docker イメージを強制再ビルド
#   --no-rebuild     Docker イメージの再ビルドをスキップ（既存イメージがあれば）
#   -y               非対話モード
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_NAME="awsim-zenoh:latest"
NVIDIA_CONTAINER_TOOLKIT_VERSION="${NVIDIA_CONTAINER_TOOLKIT_VERSION:-1.19.0-1}"

SKIP_DOCKER=false
SKIP_ZENOH=false
INSTALL_NVIDIA=true
REBUILD_IMAGE=false
SKIP_IMAGE_BUILD=false
ASSUME_YES=false
NEEDS_REBOOT=false

# CLI で明示指定されたフラグ
CLI_SKIP_DOCKER=false
CLI_SKIP_ZENOH=false
CLI_REBUILD=false
CLI_NO_REBUILD=false

log() { echo "[setup] $*"; }
warn() { echo "[setup] WARNING: $*" >&2; }

usage() {
  cat <<EOF
Usage: $0 [OPTIONS]

対話モード（既定）:
  各コンポーネントのインストール可否を確認します。
  sudo が必要な場合は、開始時にパスワードを求めます（Autoware setup-dev-env.sh と同様）。

オプション:
  --skip-docker    Docker / NVIDIA Container Toolkit をスキップ
  --skip-zenoh     ホスト側 zenoh-bridge-ros2dds をスキップ
  --rebuild        Docker イメージ awsim-zenoh:latest を強制再ビルド
  --no-rebuild     既存 Docker イメージがある場合は再ビルドしない
  -y               非対話モード（検出結果に基づき自動判断）
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --skip-docker) CLI_SKIP_DOCKER=true; SKIP_DOCKER=true; INSTALL_NVIDIA=false; shift ;;
      --skip-zenoh) CLI_SKIP_ZENOH=true; SKIP_ZENOH=true; shift ;;
      --rebuild) CLI_REBUILD=true; REBUILD_IMAGE=true; shift ;;
      --no-rebuild) CLI_NO_REBUILD=true; shift ;;
      -y) ASSUME_YES=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) echo "[setup] ERROR: 不明なオプション: $1" >&2; usage >&2; exit 1 ;;
    esac
  done
}

check_ubuntu_version() {
  if [[ -f /etc/os-release ]]; then
    # shellcheck source=/dev/null
    source /etc/os-release
    if [[ "${VERSION_ID:-}" != "24.04" ]]; then
      warn "Ubuntu 24.04 以外 (${PRETTY_NAME:-unknown}) で実行しています。"
      warn "このリポジトリは Ubuntu 24.04 + ROS 2 Jazzy を想定しています。"
    fi
  fi
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

docker_usable_without_sudo() {
  docker info >/dev/null 2>&1
}

zenoh_installed() {
  command_exists zenoh-bridge-ros2dds
}

docker_installed() {
  command_exists docker && docker --version >/dev/null 2>&1
}

nvidia_toolkit_installed() {
  command_exists nvidia-ctk && dpkg -l nvidia-container-toolkit >/dev/null 2>&1
}

image_exists() {
  docker image inspect "${IMAGE_NAME}" >/dev/null 2>&1
}

effective_user() {
  if [[ -n "${SUDO_USER:-}" ]]; then
    echo "${SUDO_USER}"
  else
    echo "${USER}"
  fi
}

configure_image_build_plan() {
  if [[ "${CLI_REBUILD}" == true ]]; then
    REBUILD_IMAGE=true
    SKIP_IMAGE_BUILD=false
    return
  fi

  if [[ "${CLI_NO_REBUILD}" == true ]]; then
    if docker_usable_without_sudo && image_exists; then
      SKIP_IMAGE_BUILD=true
      REBUILD_IMAGE=false
      log "Docker イメージ: 既存のため再ビルドしない (--no-rebuild)"
    else
      SKIP_IMAGE_BUILD=false
      REBUILD_IMAGE=true
      log "Docker イメージ: 未作成のためビルドします (--no-rebuild)"
    fi
    return
  fi

  if docker_usable_without_sudo && image_exists; then
    SKIP_IMAGE_BUILD=true
    REBUILD_IMAGE=false
  else
    SKIP_IMAGE_BUILD=false
    REBUILD_IMAGE=true
  fi
}

# default: y → 空入力または y/Y で true
prompt_yes() {
  local prompt="$1"
  local answer
  read -rp ">  ${prompt} [Y/n] " answer
  [[ -z "${answer}" || "${answer:0:1}" =~ ^[yY]$ ]]
}

# default: n → 空入力または n/N で false（y/Y のとき true）
prompt_yes_default_no() {
  local prompt="$1"
  local answer
  read -rp ">  ${prompt} [y/N] " answer
  [[ "${answer:0:1}" =~ ^[yY]$ ]]
}

confirm_start() {
  if [[ "${ASSUME_YES}" == true ]]; then
    log "非対話モードで実行します。"
    return
  fi

  echo
  echo "AWSIM ROS Bridge のセットアップを行います。"
  echo "  - ホスト: zenoh-bridge-ros2dds"
  echo "  - Docker Engine / NVIDIA Container Toolkit（未導入時）"
  echo "  - Docker イメージ: ${IMAGE_NAME}"
  echo
  if ! prompt_yes_default_no "セットアップを開始しますか"; then
    echo "[setup] キャンセルしました。"
    exit 0
  fi
}

configure_interactive() {
  if [[ "${ASSUME_YES}" == true ]]; then
    configure_non_interactive
    return
  fi

  echo
  echo "--- インストール内容の確認 ---"

  if [[ "${CLI_SKIP_ZENOH}" == false ]]; then
    if zenoh_installed; then
      log "zenoh-bridge-ros2dds: インストール済み ($(command -v zenoh-bridge-ros2dds))"
      if prompt_yes "ホスト側 zenoh のインストールをスキップしますか"; then
        SKIP_ZENOH=true
      else
        SKIP_ZENOH=false
      fi
    else
      if prompt_yes "ホスト側 zenoh-bridge-ros2dds をインストールしますか"; then
        SKIP_ZENOH=false
      else
        SKIP_ZENOH=true
      fi
    fi
  else
    log "ホスト側 zenoh: CLI 指定によりスキップ (--skip-zenoh)"
  fi

  if [[ "${CLI_SKIP_DOCKER}" == false ]]; then
    if docker_installed; then
      log "Docker: インストール済み ($(docker --version))"
      if prompt_yes "Docker Engine のインストールをスキップしますか"; then
        SKIP_DOCKER=true
      else
        SKIP_DOCKER=false
      fi
    else
      if prompt_yes "Docker Engine をインストールしますか"; then
        SKIP_DOCKER=false
      else
        SKIP_DOCKER=true
      fi
    fi
  else
    log "Docker Engine: CLI 指定によりスキップ (--skip-docker)"
    SKIP_DOCKER=true
  fi

  if [[ "${CLI_SKIP_DOCKER}" == true ]]; then
    INSTALL_NVIDIA=false
    log "NVIDIA Toolkit: CLI 指定によりスキップ (--skip-docker)"
  elif command_exists nvidia-smi; then
      if nvidia_toolkit_installed; then
        log "NVIDIA Container Toolkit: インストール済み"
        if prompt_yes "NVIDIA Container Toolkit のインストールをスキップしますか"; then
          INSTALL_NVIDIA=false
        else
          INSTALL_NVIDIA=true
        fi
      else
        echo ">  NVIDIA GPU が検出されました ($(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1 || echo GPU))"
        if prompt_yes "NVIDIA Container Toolkit をインストールしますか"; then
          INSTALL_NVIDIA=true
        else
          INSTALL_NVIDIA=false
        fi
      fi
    else
      log "nvidia-smi 未検出のため NVIDIA Container Toolkit はスキップします"
      INSTALL_NVIDIA=false
    fi

  if [[ "${CLI_REBUILD}" == true ]]; then
    REBUILD_IMAGE=true
    log "Docker イメージ: CLI 指定により再ビルド (--rebuild)"
  elif [[ "${CLI_NO_REBUILD}" == true ]]; then
    if docker_usable_without_sudo && image_exists; then
      SKIP_IMAGE_BUILD=true
      log "Docker イメージ ${IMAGE_NAME}: 既に存在します（--no-rebuild）"
    else
      REBUILD_IMAGE=true
      log "Docker イメージ ${IMAGE_NAME}: 未作成のためビルドします（--no-rebuild）"
    fi
  elif docker_usable_without_sudo && image_exists; then
    log "Docker イメージ ${IMAGE_NAME}: 既に存在します"
    if prompt_yes_default_no "Docker イメージを再ビルドしますか"; then
      REBUILD_IMAGE=true
    else
      SKIP_IMAGE_BUILD=true
    fi
  else
    log "Docker イメージ ${IMAGE_NAME}: ビルドが必要です"
    REBUILD_IMAGE=true
  fi

  echo
}

configure_non_interactive() {
  if [[ "${CLI_SKIP_ZENOH}" == false ]] && zenoh_installed; then
    SKIP_ZENOH=true
  fi

  if [[ "${CLI_SKIP_DOCKER}" == false ]] && docker_installed; then
    SKIP_DOCKER=true
  fi

  if [[ "${CLI_SKIP_DOCKER}" == false ]]; then
    if ! command_exists nvidia-smi || nvidia_toolkit_installed; then
      INSTALL_NVIDIA=false
    fi
  else
    INSTALL_NVIDIA=false
  fi

  if [[ "${CLI_REBUILD}" == true ]]; then
    REBUILD_IMAGE=true
    SKIP_IMAGE_BUILD=false
  elif [[ "${CLI_NO_REBUILD}" == true ]]; then
    configure_image_build_plan
  elif docker_usable_without_sudo && image_exists; then
    SKIP_IMAGE_BUILD=true
  else
    REBUILD_IMAGE=true
  fi
}

will_need_sudo_for_docker_group() {
  local target_user
  target_user="$(effective_user)"

  if docker_installed && ! id -nG "${target_user}" | grep -qw docker; then
    return 0
  fi
  return 1
}

will_need_sudo() {
  if [[ "${EUID}" -eq 0 ]]; then
    return 1
  fi

  if [[ "${SKIP_ZENOH}" == false ]] && ! zenoh_installed; then
    return 0
  fi

  if [[ "${SKIP_DOCKER}" == false ]] && ! docker_installed; then
    return 0
  fi

  if will_need_sudo_for_docker_group; then
    return 0
  fi

  if [[ "${INSTALL_NVIDIA}" == true ]] && ! nvidia_toolkit_installed; then
    return 0
  fi

  return 1
}

ensure_sudo_access() {
  if ! will_need_sudo; then
    return
  fi

  if ! command -v sudo >/dev/null 2>&1; then
    echo "[setup] ERROR: sudo が必要ですが、sudo コマンドが見つかりません" >&2
    exit 1
  fi

  echo
  log "パッケージのインストールに sudo 権限が必要です。"
  log "パスワードを入力してください（Autoware setup-dev-env.sh の sudo パスワード入力と同様）。"

  if ! sudo -v; then
    echo "[setup] ERROR: sudo 認証に失敗しました" >&2
    exit 1
  fi

  log "sudo 認証に成功しました"
}

install_host_zenoh() {
  if [[ "${SKIP_ZENOH}" == true ]]; then
    log "ホスト側 zenoh のインストールをスキップしました"
    return
  fi

  if zenoh_installed; then
    log "zenoh-bridge-ros2dds は既にインストール済みです"
    return
  fi

  log "ホスト側 zenoh-bridge-ros2dds をインストールします..."

  if ! command_exists curl || ! command_exists gpg; then
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends ca-certificates curl gnupg
  fi

  curl -fsSL https://download.eclipse.org/zenoh/debian-repo/zenoh-public-key \
    | sudo gpg --dearmor -o /usr/share/keyrings/zenoh.gpg
  echo "deb [signed-by=/usr/share/keyrings/zenoh.gpg] https://download.eclipse.org/zenoh/debian-repo/ /" \
    | sudo tee /etc/apt/sources.list.d/zenoh.list >/dev/null

  sudo apt-get update
  sudo apt-get install -y zenoh-bridge-ros2dds
  log "zenoh-bridge-ros2dds をインストールしました"
}

configure_docker_group() {
  local target_user
  target_user="$(effective_user)"

  if ! docker_installed; then
    return
  fi

  if ! getent group docker >/dev/null 2>&1; then
    sudo groupadd docker
  fi

  if ! id -nG "${target_user}" | grep -qw docker; then
    sudo usermod -aG docker "${target_user}"
    NEEDS_REBOOT=true
    log "ユーザ ${target_user} を docker グループに追加しました"
  fi
}

install_docker_engine() {
  if [[ "${SKIP_DOCKER}" == false ]] && ! docker_installed; then
    log "Docker Engine をインストールします..."

    sudo apt-get update
    sudo apt-get install -y ca-certificates curl

    sudo install -m 0755 -d /etc/apt/keyrings
    sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
      -o /etc/apt/keyrings/docker.asc
    sudo chmod a+r /etc/apt/keyrings/docker.asc

    # shellcheck source=/dev/null
    source /etc/os-release
    local codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
    if [[ -z "${codename}" ]]; then
      echo "[setup] ERROR: Ubuntu コードネームを取得できませんでした" >&2
      exit 1
    fi

    sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: ${codename}
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF

    sudo apt-get update
    sudo apt-get install -y \
      docker-ce docker-ce-cli containerd.io \
      docker-buildx-plugin docker-compose-plugin

    log "Docker Engine をインストールしました"
  elif docker_installed; then
    log "Docker は既にインストール済みです: $(docker --version)"
  else
    log "Docker Engine のインストールをスキップしました"
  fi

  configure_docker_group
}

install_nvidia_container_toolkit() {
  if [[ "${INSTALL_NVIDIA}" == false ]]; then
    return
  fi

  if nvidia_toolkit_installed; then
    log "NVIDIA Container Toolkit は既にインストール済みです"
    return
  fi

  if ! command_exists nvidia-smi; then
    warn "nvidia-smi が見つかりません。NVIDIA Container Toolkit をスキップします。"
    return
  fi

  log "NVIDIA Container Toolkit をインストールします (version=${NVIDIA_CONTAINER_TOOLKIT_VERSION})..."

  sudo apt-get update
  sudo apt-get install -y --no-install-recommends ca-certificates curl gnupg2

  curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
    | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg

  curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
    | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
    | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list >/dev/null

  sudo sed -i -e '/experimental/ s/^#//g' /etc/apt/sources.list.d/nvidia-container-toolkit.list

  sudo apt-get update
  sudo apt-get install -y \
    "nvidia-container-toolkit=${NVIDIA_CONTAINER_TOOLKIT_VERSION}" \
    "nvidia-container-toolkit-base=${NVIDIA_CONTAINER_TOOLKIT_VERSION}" \
    "libnvidia-container-tools=${NVIDIA_CONTAINER_TOOLKIT_VERSION}" \
    "libnvidia-container1=${NVIDIA_CONTAINER_TOOLKIT_VERSION}"

  sudo nvidia-ctk runtime configure --runtime=docker
  sudo systemctl restart docker

  log "NVIDIA Container Toolkit をインストールしました"
}

install_docker_stack() {
  install_docker_engine
  install_nvidia_container_toolkit
}

build_docker_image() {
  if [[ "${NEEDS_REBOOT}" == true ]]; then
    log "docker グループ追加のため、イメージビルドは再起動後の verify-setup.sh で行います"
    return
  fi

  if [[ "${SKIP_IMAGE_BUILD}" == true ]] && [[ "${REBUILD_IMAGE}" == false ]]; then
    log "Docker イメージのビルドをスキップしました"
    return
  fi

  if [[ "${REBUILD_IMAGE}" == false ]] && image_exists; then
    log "Docker イメージ ${IMAGE_NAME} は既に存在します"
    return
  fi

  if ! docker_usable_without_sudo; then
    warn "sudo なしで docker が使えないため、イメージビルドをスキップします"
    warn "再起動後に ./scripts/verify-setup.sh を実行してください（イメージビルド込み）"
    return
  fi

  log "Docker イメージ ${IMAGE_NAME} をビルドします..."
  docker build -f "${SCRIPT_DIR}/docker/Dockerfile" -t "${IMAGE_NAME}" "${SCRIPT_DIR}"
  log "Docker イメージのビルドが完了しました"
}

print_plan() {
  echo
  echo "--- 実行内容 ---"
  echo "  zenoh (ホスト)     : $([[ "${SKIP_ZENOH}" == true ]] && echo スキップ || echo インストール)"
  echo "  Docker Engine      : $([[ "${SKIP_DOCKER}" == true ]] && echo スキップ || echo インストール/確認)"
  echo "  NVIDIA Toolkit     : $([[ "${INSTALL_NVIDIA}" == true ]] && echo インストール || echo スキップ)"
  echo "  Docker イメージ    : $([[ "${SKIP_IMAGE_BUILD}" == true && "${REBUILD_IMAGE}" == false ]] && echo スキップ || echo ビルド)"
  echo
}

print_summary() {
  cat <<EOF

========================================
 awsim_ros_bridge セットアップ完了
========================================

次のステップ:
  1. README.md の手順に従い、必要なら再起動
  2. ./scripts/verify-setup.sh（イメージビルド + 環境確認）
  3. README.md の「起動手順」に従って bridge と AWSIM を起動

詳細: README.md
EOF

  if [[ "${NEEDS_REBOOT}" == true ]]; then
    cat <<EOF

[!] docker グループへの追加を行いました。
    グループ変更は再起動後に反映されます（ログアウトだけでは不十分なことが多い）。
    Docker イメージのビルドは再起動後の verify-setup.sh が行います。

    sudo reboot
    cd ${SCRIPT_DIR}
    ./scripts/verify-setup.sh
EOF
  else
    cat <<EOF

    ./scripts/verify-setup.sh で環境を確認してください。
EOF
  fi
}

main() {
  parse_args "$@"
  check_ubuntu_version
  confirm_start
  configure_interactive
  print_plan

  if [[ "${ASSUME_YES}" == false ]]; then
    if ! prompt_yes "上記の内容で実行しますか"; then
      echo "[setup] キャンセルしました。"
      exit 0
    fi
  fi

  ensure_sudo_access

  log "awsim_ros_bridge セットアップを開始します..."

  install_host_zenoh
  install_docker_stack
  build_docker_image

  print_summary
}

main "$@"
