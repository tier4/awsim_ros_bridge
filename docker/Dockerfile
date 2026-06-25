# AWSIM (Humble) と zenoh-bridge-ros2dds を同居させる最小イメージ。
# ベース: osrf/ros:humble-desktop
FROM osrf/ros:humble-desktop

ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
     curl gnupg ca-certificates \
     && curl -L https://download.eclipse.org/zenoh/debian-repo/zenoh-public-key \
     | gpg --dearmor -o /usr/share/keyrings/zenoh.gpg \
     && echo "deb [signed-by=/usr/share/keyrings/zenoh.gpg] https://download.eclipse.org/zenoh/debian-repo/ /" \
     > /etc/apt/sources.list.d/zenoh.list \
     && apt-get update && apt-get install -y --no-install-recommends \
     zenoh-bridge-ros2dds \
     && rm -rf /var/lib/apt/lists/*

WORKDIR /workspace
