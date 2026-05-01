# AWSIM ROS Bridge

AWSIM 公式は ROS 2 Humble にしか対応しておらず、Ubuntu 24.04 / ROS 2 Jazzy 環境では Jazzy のノードと直接通信できない。
このリポジトリは **Eclipse Zenoh** (`zenoh-bridge-ros2dds`) を使い、Humble 側 AWSIM と Jazzy 側ノードの間で CDR バイト列を中継する手順をまとめたもの。

## 1. 構成

```mermaid
flowchart TD
  subgraph Host [Host: Ubuntu 24.04 + Jazzy]
    subgraph Container [Docker: Ubuntu 22.04 + Humble]
      AWSIM[AWSIM binary] -->|"DDS<br/>(domain X)"| BR_H[zenoh-bridge-ros2dds]
    end
    BR_J[zenoh-bridge-ros2dds] -->|"DDS<br/>(domain Y)"| JazzyNode[Jazzy ノード群]
    BR_H <-->|"Zenoh (tcp/7447)"| BR_J
  end
```

- ZenohはCDRをそのまま中継するので、メッセージ型は **Humble / Jazzy で同じ `pkg/msg/Name` かつ同じ定義** であることが必須。 なお JazzyとHumbleでAWSIMに関連するtopicはすべて互換性がある。
- AWSIM (Humble) 側と Jazzy 側で `ROS_DOMAIN_ID` を **別の値** にしておくと、素の DDS マルチキャストで両者が直結する事故を防げる（Zenoh だけを経路として使わせる）。

## 2. 前提

- ホスト: Ubuntu 24.04 + ROS 2 Jazzy
- Docker（NVIDIA GPU 利用も利用できるようにするために nvidia-container-toolkit もインストール）
- `7447/tcp` がホスト <-> コンテナ間で疎通できること

## 3. インストール

### 3.1. ホスト側（Jazzy）

Eclipse Zenoh 公式 apt リポジトリから: 
> https://github.com/eclipse-zenoh/zenoh-plugin-ros2dds#linux-debian
```bash
curl -L https://download.eclipse.org/zenoh/debian-repo/zenoh-public-key \
  | sudo gpg --dearmor -o /usr/share/keyrings/zenoh.gpg
echo "deb [signed-by=/usr/share/keyrings/zenoh.gpg] https://download.eclipse.org/zenoh/debian-repo/ /" \
  | sudo tee /etc/apt/sources.list.d/zenoh.list

sudo apt update
sudo apt install -y zenoh-bridge-ros2dds
```

### 3.2. DockerとNVIDIA Container Toolkitのインストール

これを参考にセットアップする。
[Dockerを用いたpilot-autoイメージのテスト(GUIもサポート)](https://tier4.atlassian.net/wiki/spaces/AIP/pages/5130977300/2026-04-13+Ubuntu24.04+Autoware#4-.Docker%E3%82%92%E7%94%A8%E3%81%84%E3%81%9Fpilot-auto%E3%82%A4%E3%83%A1%E3%83%BC%E3%82%B8%E3%81%AE%E3%83%86%E3%82%B9%E3%83%88-(GUI%E3%82%82%E3%82%B5%E3%83%9D%E3%83%BC%E3%83%88))

### 3.3. コンテナ側（Humble）

[`docker/Dockerfile`](docker/Dockerfile) で `osrf/ros:humble-desktop` に `zenoh-bridge-ros2dds` を載せたイメージをビルドする:

```bash
cd /path/to/awsim_ros_bridge
docker build -f docker/Dockerfile -t awsim-zenoh:latest .
```

## 4. 起動手順

### 4.1. ホスト側（Jazzy）で listener bridge を起動

```bash
source /opt/ros/jazzy/setup.bash

zenoh-bridge-ros2dds \
  --listen tcp/0.0.0.0:7447 \
  --namespace / \
  peer
```

- `--listen tcp/0.0.0.0:7447`: コンテナから接続できるよう全 IF で待受。
- ROS_DOMAIN_IDは `-d <ROS_DOMAIN_ID>` で指定する。指定しない場合、コンテナ内の`$ROS_DOMAIN_ID`の値が使われる。
- `peer`: Zenoh ルータなしの P2P。

### 4.2. AWSIM 用コンテナを起動

```bash
docker run -it --rm \
  --gpus all \
  --network host \
  --ipc=host \
  -e DISPLAY=$DISPLAY \
  -v $HOME/.Xauthority:/root/.Xauthority \
  -v /tmp/.X11-unix:/tmp/.X11-unix \
  -v /path/to/AWSIM-Demo:/awsim:ro \
  awsim-zenoh:latest
```

> [!NOTE]
> Zenoh は CDR を中継するだけなので、AWSIM <-> Jazzy 通信そのものは RMW を揃えなくても動く。
> AWSIM Demo の内蔵 DDS（CycloneDDS）に合わせて `RMW_IMPLEMENTATION` をコンテナ側でも CycloneDDS に揃えたい場合は、`Dockerfile` に `ros-humble-rmw-cyclonedds-cpp` を追記し、`-e RMW_IMPLEMENTATION=rmw_cyclonedds_cpp -e CYCLONEDDS_URI=...` を渡す。

### 4.3. コンテナ内で client bridge と AWSIM を起動

```bash
# 起動中のコンテナに入る
docker exec -it <container_id> /bin/bash

# 以下はコンテナ内で実行する
source /opt/ros/humble/setup.bash

zenoh-bridge-ros2dds \
  --connect tcp/host.docker.internal:7447 \
  --namespace / \
  peer &

/awsim/AWSIM-Demo.x86_64
```

- `host.docker.internal` が解決できないときは `172.17.0.1`（Docker 既定 bridge のホスト IP）または `--add-host=host.docker.internal:host-gateway` を `docker run` に追加する。`--network host` 構成なら `tcp/127.0.0.1:7447` でも可。
- ROS_DOMAIN_IDは `-d <ROS_DOMAIN_ID>` で指定する。指定しない場合、コンテナ内の`$ROS_DOMAIN_ID`の値が使われる。

### 4.4. ホスト Jazzy 側で動作確認

```bash
source /opt/ros/jazzy/setup.bash
ros2 topic list
ros2 topic echo /sensing/imu/tamagawa/imu_raw
```

## 5. 特定の topic だけを中継する

`zenoh-bridge-ros2dds` の CLI には topic フィルタのフラグはなく、JSON5 設定ファイルを `-c` で渡す形で指定する。`plugins.ros2dds.allow` または `plugins.ros2dds.deny` セクションに interface 種別ごと（`publishers` / `subscribers` / `service_servers` / `service_clients` / `action_servers` / `action_clients`）に正規表現リストを書く。

- `allow` と `deny` は同時指定不可。
- `allow` を使うと「**書いたものだけ通す**」。空配列(`[]`)にした種類は **全部塞ぐ** 意味になる。
- `deny` を使うと「**書いたもの以外を通す**」。空配列(`[]`)にした種類は **全部通す** 意味になる。
- 各正規表現は interface 名に **フルマッチ** で評価される（部分一致したいなら `.*` で挟む）。
- フィルタは bridge の **片側に書けば十分**（discovery 段階で route が作られないので、対向側にも伝播しない）。

このリポジトリには AWSIM 用の例として [`config/bridge.json5`](config/bridge.json5) を置いている。起動時に `-c` で渡す:

```bash
# ホスト側 (Jazzy)
zenoh-bridge-ros2dds \
  -c /path/to/awsim_ros_bridge/config/bridge.json5 \
  --listen tcp/0.0.0.0:7447 \
  peer

# コンテナ側 (Humble)
zenoh-bridge-ros2dds \
  -c /path/to/awsim_ros_bridge/config/bridge.json5 \
  --connect tcp/host.docker.internal:7447 \
  peer
```

CLI フラグ（`--namespace`, `-d`, `--listen`, `--connect` など）は設定ファイルの値を **上書き** するので併用可。

動作確認には bridge に `--rest-http-port 8000` を付けて、admin space から実際に張られた route を一覧すると分かりやすい:

```bash
curl http://localhost:8000/@/local/ros2/route/**
```

ここに出てこない topic は filter で弾かれている、という切り分けができる。

---

## 9. Host環境でAWSIMを起動する試行錯誤

> HostでAWSIMを動かして、Dockerの中でzenoh-bridge-ros2ddsを起動する仕組みができれば、GPU対応のDockerセットアップやいくつかのDocker起動の引数を簡略化できる。

### 9.1. 動いたことがあるAWSIM起動方法

GUI ダブルクリック + `docker run -it --rm   --network host --ipc=host ros:humble`
GUI ダブルクリック + `docker run -it --rm -v $(pwd):/ros2_ws -w /ros2_ws ros:humble`

> どうにも通信できるときとできないときがあって,コレ自体も挙動が謎。

### 9.2. 動作未確認

```bash
#!/usr/bin/bash
set -euo pipefail

env -i \
  HOME="$HOME" \
  USER="$USER" \
  DISPLAY="${DISPLAY:-:0}" \
  WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-}" \
  XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}" \
  XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
  DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
  PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
  LANG="${LANG:-C.UTF-8}" \
  ROS_DOMAIN_ID=42 \
  /path/to/AWSIM-Demo/AWSIM-Demo.x86_64 "$@"
```
