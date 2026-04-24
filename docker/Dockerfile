# AWSIM を Humble 期待の Linux 上で動かし、humble_tap ブリッジを同梱する。
# ベース: Ubuntu 22.04 + ROS2 Humble（`docker.io/osrf/ros` タグは随時更新される; 都度 `docker pull` を確認）
FROM ros:humble

ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3-yaml \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
ENV PYTHONPATH=/app
ENV BRIDGE_CONFIG=/app/config/topics.example.yaml
ENV BRIDGE_ENABLE=1
# Linux 上のデフォルト Docker ブリッジ経由のホスト向け
ENV BRIDGE_HOST=172.17.0.1
ENV BRIDGE_PORT=7420

COPY bridge/ /app/bridge/
COPY config/ /app/config/
COPY docker/entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
CMD ["bash"]
