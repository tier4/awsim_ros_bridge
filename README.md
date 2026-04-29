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

---

# 代替手法: Zenoh (`zenoh-bridge-ros2dds`)

上記の独自 TCP ブリッジの代わりに、**Eclipse Zenoh** の ROS 2 DDS ブリッジを使えば、自前のシリアライザやトピック列挙を書かずに同じことができる。AWSIM バイナリには手を加えず、Humble 側と Jazzy 側でそれぞれ `zenoh-bridge-ros2dds` を走らせ、両者を Zenoh セッション（既定 `tcp/7447`）で接続する方式。

## 原理（Zenoh 版）

- Humble 側: コンテナ内で `zenoh-bridge-ros2dds` を起動。AWSIM が DDS で出す topic を拾って Zenoh へ。
- Jazzy 側: ホストで `zenoh-bridge-ros2dds` を起動。Zenoh から受け取った topic を Jazzy の DDS に再放流。
- **ペイロードは CDR のまま中継**されるので、メッセージ型は「Humble/Jazzy で同じ `pkg/msg/Name` かつ同じ定義」である必要がある（`std_msgs` / `sensor_msgs` 等は共通）。

```mermaid
flowchart LR
  subgraph Container [Docker: Ubuntu 22.04 + Humble]
    AWSIM[AWSIM binary] -->|DDS| BR_H[zenoh-bridge-ros2dds<br/>Humble side]
  end

  subgraph Host [Host: Ubuntu 24.04 + Jazzy]
    BR_J[zenoh-bridge-ros2dds<br/>Jazzy side] -->|DDS| JazzyNode[Jazzy のノード群]
  end

  BR_H <-->|"Zenoh (tcp/7447)"| BR_J
```

この方式では、このリポジトリの [`bridge/humble_tap.py`](bridge/humble_tap.py) / [`bridge/jazzy_relay.py`](bridge/jazzy_relay.py) / [`config/topics.example.yaml`](config/topics.example.yaml) は **使用しない**。

## 前提（Zenoh 版）

- ホスト（例: Ubuntu 24.04）に **ROS 2 Jazzy**。
- Docker。
- `7447/tcp` が Docker ブリッジ越しに到達可能であること（ファイアウォールを開ける）。
- Humble 側と Jazzy 側で **`ROS_DOMAIN_ID` を別の値**にしておくと、素の DDS マルチキャストで両者が直結する事故が防げる（例: Humble=`42`、Jazzy=`0`）。

## インストール

### ホスト側（Jazzy）

Eclipse Zenoh 公式 apt リポジトリからインストールする。

```bash
source /opt/ros/jazzy/setup.bash

curl -L https://download.eclipse.org/zenoh/debian-repo/zenoh-public-key \
  | sudo gpg --dearmor -o /usr/share/keyrings/zenoh.gpg
echo "deb [signed-by=/usr/share/keyrings/zenoh.gpg] \
https://download.eclipse.org/zenoh/debian-repo/ /" \
  | sudo tee /etc/apt/sources.list.d/zenoh.list

sudo apt update
sudo apt install -y zenoh-bridge-ros2dds
```

`ros-jazzy-zenoh-bridge-ros2dds` が利用可能な場合はそちらでも可。

### コンテナ側（Humble）

[`docker/Dockerfile`](docker/Dockerfile) に同じ手順を追加するのが簡単。例:

```dockerfile
FROM osrf/ros:humble-desktop
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
      curl gnupg ca-certificates \
 && curl -L https://download.eclipse.org/zenoh/debian-repo/zenoh-public-key \
      | gpg --dearmor -o /usr/share/keyrings/zenoh.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/zenoh.gpg] \
https://download.eclipse.org/zenoh/debian-repo/ /" \
      > /etc/apt/sources.list.d/zenoh.list \
 && apt-get update && apt-get install -y --no-install-recommends \
      zenoh-bridge-ros2dds \
 && rm -rf /var/lib/apt/lists/*
```

## 起動手順

### 1. ホスト側 Jazzy で listener として起動

```bash
source /opt/ros/jazzy/setup.bash
export ROS_DOMAIN_ID=0

zenoh-bridge-ros2dds \
  --mode peer \
  --listen tcp/0.0.0.0:7447 \
  --namespace / \
  --allow '.*'
```

- `--mode peer`: Zenoh ルータなしの P2P。
- `--listen tcp/0.0.0.0:7447`: コンテナから接続できるよう全 IF で待受。
- `--allow`: 中継する key（ROS topic 名に対応）の正規表現。**本番では必要な topic に絞る**。
  - 例: `--allow '^/awsim/.*$|^/sensing/.*$'`

### 2. コンテナ側 Humble でブリッジ + AWSIM を起動

```bash
docker run -it --rm \
  --add-host=host.docker.internal:host-gateway \
  -v /path/to/awsim:/app/awsim \
  aws_im:latest
```

コンテナ内:

```bash
source /opt/ros/humble/setup.bash
export ROS_DOMAIN_ID=42

zenoh-bridge-ros2dds \
  --mode peer \
  --connect tcp/host.docker.internal:7447 \
  --namespace / \
  --allow '.*' &

/app/awsim/<AWSIM 実行ファイル>
```

- Linux の既定 Docker bridge なら `host.docker.internal` の代わりに `172.17.0.1` でも可。
- `--connect` で Jazzy 側の待受に向かって接続する。

### 3. 動作確認

Jazzy 側の別ターミナルで:

```bash
source /opt/ros/jazzy/setup.bash
ros2 topic list
ros2 topic echo /<AWSIM が出す topic>
```

## よく使うオプション

| オプション | 役割 |
|------------|------|
| `--mode peer` / `--mode client` | Zenoh ルータなし P2P / ルータ `zenohd` を使う場合のクライアント |
| `--listen tcp/<addr>:<port>` | 受け側（Jazzy）。既定 `7447` |
| `--connect tcp/<host>:<port>` | 送り側（Humble）。ホストに合わせる |
| `--namespace /ns/` | ブリッジを通す topic にプレフィックスを付与 |
| `--allow '<regex>'` / `--deny '<regex>'` | 通す／通さない topic のフィルタ |
| `-c <path.json5>` | JSON5 で詳細設定（QoS マッピング等） |

## 注意点

- **型の互換性**: Zenoh ブリッジは CDR バイト列を中継するだけなので、同一 `pkg/msg/Name` かつ同じフィールド定義であることが必須。`autoware_auto_msgs` のように distro をまたいで変更されているパッケージは、事前に同一化するか、別途 rename レイヤが必要。
- **ROS_DOMAIN_ID の分離**: Humble と Jazzy を別 `ROS_DOMAIN_ID` にしておくことで、素の DDS マルチキャストで両者が直結する事故を防げる（Zenoh だけを経路として使わせる）。
- **DDS のマルチキャスト制限**: 必要なら `CYCLONEDDS_URI` や `FASTRTPS_DEFAULT_PROFILES_FILE` でディスカバリをループバック限定にする。
- **ファイアウォール**: `7447/tcp` を開ける。

## 両方式の使い分け

|  | 本リポジトリの TCP ブリッジ | Zenoh 版 |
|---|---|---|
| 依存 | `rclpy` のみ | `zenoh-bridge-ros2dds`（要 apt/deb） |
| topic 追加 | YAML に列挙 | `--allow` の正規表現 |
| 高帯域 (`PointCloud2` 等) | Python 経由で重い | C++/Rust 実装で低オーバヘッド |
| 拡張性 (WAN・ルータ) | 自作 | `zenohd` ルータで素直に拡張可能 |
| 実装学習・最小例 | 読みやすい | ブラックボックスに近い |

恒久運用なら **Zenoh 版**、短期の PoC や教材目的なら **TCP ブリッジ版**、と選ぶのが実用的。
