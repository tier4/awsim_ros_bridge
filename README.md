# AWSIM ROS Bridge

AWSIM はオフィシャルでは ROS2 Humbleにのみ対応しており、Jazzyには対応していない。
すでにリリースされているバイナリを利用すると、Ubuntu 24.04では起動することはできるが、ROS2 Humbleのtopicをpublishする。
Ubuntu 24.04ではROS2 Jazzyを利用する必要があるため、直接は通信できない。

このツールは、Docker内で **Ubuntu 22.04 + ROS2 Humble** 上に AWSIM を置き、同一マシン上の **ROS2 Jazzy** へ、ROS/ DDS ではなく **TCP 上の独自バイナリフレーム**に一度載せ替えて転送する。

## 原理

ROS2 の複数バージョン間の公式ブリッジは提供されていない。そこで **Humble 側**で `rclpy` の `serialize_message` により CDR バイト列化し、**TCP** で **Jazzy 側**の `jazzy_relay` へ送り、同型名の `deserialize_message` 後に同じ topic 名へ `publish` する。

- **コンテナ内 (Humble)**: `bridge.humble_tap` … topic 一覧（YAML）に従い subscribe → 送信
- **ホスト (Jazzy)**: `bridge.jazzy_relay` … TCP 待受 → キュー経由で executor 上から publish

## 前提

- ホスト（例: Ubuntu 24.04）に **ROS 2 Jazzy**（`jazzy` パッケージと `rclpy` 等）
- Docker
- ブラウンフィルタリング: 転送する各メッセージ型は、Humble と Jazzy で **同一 `pkg/msg/Name` の定義**であること（多くの `std_msgs` / `sensor_msgs` 等は共通）

## ビルド

リポジトリのルートで次を実行する（イメージ名は任意; 例は README 従来どおり `aws_im:latest`）。

```bash
cd /path/to/awsim_ros_bridge
docker build -f docker/Dockerfile -t aws_im:latest .
```

## 設定

- [`config/topics.example.yaml`](config/topics.example.yaml) を `config/topics.yaml` としてコピーし、AWSIM が出す **topic 名**と **型**に編集する。
- イメージ内のデフォルト `BRIDGE_CONFIG` は `topics.example.yaml` だが、ビルド後は `-v` で上書きマウントする運用を推奨する。

## 起動手順（典型的な順序）

1. ホストで Jazzy を有効化し、**先に** `jazzy_relay` を起動する（`7420` で待受; 未接続の間、コンテナ側 `humble_tap` はリトライ接続を続ける）。

   ```bash
   source /opt/ros/jazzy/setup.bash
   cd /path/to/awsim_ros_bridge
   PYTHONPATH=$PWD python3 -m bridge.jazzy_relay
   ```

2. コンテナを起動し、**AWSIM の置き場所**をマウントする。ホストからの TCP をブリッジ用デフォルト（`172.17.0.1:7420`）へ届けられるようにする。Podman/Rootless 等では `BRIDGE_HOST` の実 IP に合わせる。

   **Linux (Docker ブリッジでホスト=172.17.0.1 になる場合):**

   ```bash
   docker run -it --rm \
     -e BRIDGE_HOST=172.17.0.1 -e BRIDGE_PORT=7420 \
     -v /path/to/awsim:/app/awsim \
     -v /path/to/your/config/topics.yaml:/app/config/topics.yaml:ro \
     aws_im:latest
   ```

   `host.docker.internal` を使う場合（Docker 20.10+ かつ `--add-host=host.docker.internal:host-gateway` 付与時）:

   ```bash
   docker run -it --rm \
     --add-host=host.docker.internal:host-gateway \
     -e BRIDGE_HOST=host.docker.internal -e BRIDGE_PORT=7420 \
     -v /path/to/awsim:/app/awsim \
     -v /path/to/your/config/topics.yaml:/app/config/topics.yaml:ro \
     aws_im:latest
   ```

3. コンテナ内で `source /opt/ros/humble/setup.bash` の上、AWSIM バイナリや必要な launch を実行する（`entrypoint` は同時に `humble_tap` を起動している）。

4. ホスト側 Jazzy のノードで、**設定したのと同じ topic 名**（型も一致）で subscribe/echo すれば、コンテナ内 Humble 由来の流れが届く。

### 主要な環境変数

| 変数 | 既定 | 役割 |
|------|------|------|
| `BRIDGE_ENABLE` | `1` | `0` だと `humble_tap` を起動しない（entrypoint） |
| `BRIDGE_CONFIG` | `/app/config/topics.example.yaml` | tap が読む topic 設定 YAML |
| `BRIDGE_HOST` / `BRIDGE_PORT` (tap) | `172.17.0.1` / `7420` | ホスト上 `jazzy_relay` へ接続先 |
| `BRIDGE_LISTEN` / `BRIDGE_PORT` (relay) | `0.0.0.0` / `7420` | ホスト側待受アドレス |

`humble_tap` 側と `jazzy_relay` 側の **TCP 番号を一致**させること。

## ファイル構成

- [`bridge/`](bridge/) — フレーム形式、Humble 側タップ、Jazzy 側リレー
- [`docker/`](docker/) — `Dockerfile` と `entrypoint.sh`
- [`config/topics.example.yaml`](config/topics.example.yaml) — 設定例（テスト用 topic を1件含む）

## 制限

- 高帯域 topic（大きな `PointCloud2` 等）では、キュー・1ms タイマ・`BRIDGE_PUMP_BUDGET` により遅延やドロップの可能性がある。本番用には `BRIDGE_PUMP_BUDGET` や `BRIDGE_QUEUE`、QoS のチューニングが必要になる。
- 同一 RMW/シリアル形式（CDR）を前提にしている; 不整合な型や ABI 非互換型は失敗しうる。
