# AWSIM ROS Bridge

AWSIM はオフィシャルでは ROS2 Humbleにのみ対応しており、Jazzyには対応していない。
すでにリリースされているバイナリを利用すると、Ubuntu 24.04では起動することはできるが、ROS2 Humbleのtopicをpublishする。
Ubuntu 24.04ではROS2 Jazzyを利用する必要があるため、直接は通信できない。

**代替手法: Zenoh (`zenoh-bridge-ros2dds`)**

**Eclipse Zenoh** の ROS 2 DDS ブリッジを使えば、自前のシリアライザやトピック列挙を書かずに同じことができる。AWSIM バイナリには手を加えず、Humble 側と Jazzy 側でそれぞれ `zenoh-bridge-ros2dds` を走らせ、両者を Zenoh セッション（既定 `tcp/7447`）で接続する方式。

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
ros2 topic echo /sensing/imu/tamagawa/imu_raw
```

## 注意点

- **型の互換性**: Zenoh ブリッジは CDR バイト列を中継するだけなので、同一 `pkg/msg/Name` かつ同じフィールド定義であることが必須。`autoware_auto_msgs` のように distro をまたいで変更されているパッケージは、事前に同一化するか、別途 rename レイヤが必要。
- **ROS_DOMAIN_ID の分離**: Humble と Jazzy を別 `ROS_DOMAIN_ID` にしておくことで、素の DDS マルチキャストで両者が直結する事故を防げる（Zenoh だけを経路として使わせる）。
- **DDS のマルチキャスト制限**: 必要なら `CYCLONEDDS_URI` や `FASTRTPS_DEFAULT_PROFILES_FILE` でディスカバリをループバック限定にする。
- **ファイアウォール**: `7447/tcp` を開ける。


## AWSIM running on Docker

> [!NOTE]
> cycloneddsを指定しなくてもOK。指定する場合は ros-humble-rmw-cyclonedds-cpp のinstallが必要で、以下の変数を渡せばOK
> ```
>  DDS_PATH=$(echo "$CYCLONEDDS_URI" | sed 's|^file://||')
>  ...
> -e CYCLONEDDS_URI=$CYCLONEDDS_URI \
> -e RMW_IMPLEMENTATION=$RMW_IMPLEMENTATION\
> -v "$DDS_PATH:$DDS_PATH" \
> ```


```
#!/usr/bin/bash

DDS_PATH=$(echo "$CYCLONEDDS_URI" | sed 's|^file://||')
docker run -it --rm \
  --gpus all \
  --network host \
  --ipc=host \
  -v $(pwd):/ros2_ws -w /ros2_ws \
  -e DISPLAY=$DISPLAY \
  -e CYCLONEDDS_URI=$CYCLONEDDS_URI \
  -v $HOME/.Xauthority:/home/autoware/.Xauthority \
  -v /tmp/.X11-unix:/tmp/.X11-unix \
  -v "$DDS_PATH:$DDS_PATH" \
  osrf/ros:humble-desktop
```




---

# Host環境でAWSIMを起動する試行錯誤

> HostでAWSIMを動かして、Dockerの中でzenoh-bridge-ros2ddsを起動する仕組みができれば、GPU対応のDockerセットアップやいくつかのDocker起動の引数を簡略化できる。

## 動いたことがあるAWSIM起動方法

GUI ダブルクリック + `docker run -it --rm   --network host --ipc=host ros:humble`
GUI ダブルクリック + `docker run -it --rm -v $(pwd):/ros2_ws -w /ros2_ws ros:humble`

```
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
  /home/kento-yabuuchi-2/Downloads/AWSIM-Demo/AWSIM-Demo.x86_64
```

+ `docker run -it --rm -v $(pwd):/ros2_ws -w /ros2_ws ros:humble`
+ `docker run -it --rm   --network host --ipc=host ros:humble`


## 以下は動作未確認

```
DDS_PATH=$(echo "$CYCLONEDDS_URI" | sed 's|^file://||')

docker run -it --rm \
  --gpus all \
  --network host \
  --ipc=host \
  -e ROS_DOMAIN_ID=$ROS_DOMAIN_ID \
  -e RMW_IMPLEMENTATION=$RMW_IMPLEMENTATION \
  -e DISPLAY=$DISPLAY \
  -e CYCLONEDDS_URI=$CYCLONEDDS_URI \
  -v /tmp/.X11-unix:/tmp/.X11-unix \
  -v "$DDS_PATH:$DDS_PATH" \
  ros:humble

sudo apt update
sudo apt install ros-humble-rmw-cyclonedds-cpp
```


```
docker run -it --rm -e ROS_DOMAIN_ID=$ROS_DOMAIN_ID -e ROS_LOCALHOST_ONLY=1 ros:humble
$ ros2 node list
```