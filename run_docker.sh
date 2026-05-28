#!/usr/bin/bash
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "Usage: $0 <AWSIM directory path>"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

xhost +local:root >/dev/null

docker run -it --rm \
  --gpus all \
  --network host \
  --ipc=host \
  -e ROS_DOMAIN_ID=11 \
  -e ROS_LOCALHOST_ONLY=1 \
  -e DISPLAY=$DISPLAY \
  -v $HOME/.Xauthority:/root/.Xauthority \
  -v /tmp/.X11-unix:/tmp/.X11-unix \
  -v "$SCRIPT_DIR/config:/config:ro" \
  -v "$1:/awsim:ro" \
  -w /awsim \
  awsim-zenoh:latest