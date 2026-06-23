# AWSIM ROS Bridge

AWSIM は ROS 2 Humble 向けのため、Ubuntu 24.04 / ROS 2 Jazzy 上のノードと直接 DDS 通信できません。
本リポジトリは **Eclipse Zenoh** (`zenoh-bridge-ros2dds`) で Humble 側（Docker 内 AWSIM）と Jazzy 側（ホスト）のトピックを中継する手順と設定を提供します。

AWSIM 関連トピックは Humble / Jazzy でメッセージ定義が互換のため、CDR をそのまま中継すれば動作します。

## 構成

```mermaid
flowchart TD
  subgraph Host [Host: Ubuntu 24.04 + Jazzy]
    subgraph Container [Docker: Ubuntu 22.04 + Humble]
      AWSIM[AWSIM binary] -->|"DDS<br/>(domain X)"| BR_H[zenoh-bridge-ros2dds]
    end
    BR_J[zenoh-bridge-ros2dds] -->|"DDS<br/>(domain Y)"| JazzyNode[Jazzy nodes]
    BR_H <-->|"Zenoh (tcp/7447)"| BR_J
    AWSIM -->|"UDP<br/>(LiDAR)"| JazzyNode
  end
```

- Zenoh は CDR を中継するため、メッセージ型は **Humble / Jazzy で同じ `pkg/msg/Name` かつ同じ定義** である必要があります。
- コンテナとホストで `ROS_DOMAIN_ID` を **別の値** にすると、DDS マルチキャストによる意図しない直結を防げます（`run_docker.sh` はコンテナ側 `11`、ホスト側は既定 `0`）。

## 前提

| 項目 | 内容 |
|------|------|
| OS | Ubuntu 24.04 |
| ROS | ホストに ROS 2 Jazzy（Autoware 開発環境） |
| GPU | AWSIM 表示用（NVIDIA GPU + ドライバ） |
| Docker | Engine + NVIDIA Container Toolkit |

Autoware の環境構築（`setup-dev-env.sh` 等）で Docker が既に入っている場合は、対話モードで「スキップ」を選ぶか、`-y` で自動判断されます。

## セットアップ

```bash
cd awsim_ros_bridge
chmod +x setup.sh scripts/*.sh run_docker.sh
./setup.sh
```

対話モード（既定）では Autoware の `setup-dev-env.sh` と同様に:

1. セットアップ開始の確認
2. zenoh / Docker / NVIDIA Toolkit / イメージビルドの可否を個別に確認
3. sudo が必要な場合、**開始時にパスワードを入力**（`sudo -v`）
4. 実行内容の最終確認

`setup.sh` が行うこと:

1. ホストに `zenoh-bridge-ros2dds` をインストール（未導入時）
2. Docker Engine + NVIDIA Container Toolkit をインストール（未導入時）
3. Docker イメージ `awsim-zenoh:latest` をビルド（**既に docker グループに入っている場合のみ**）

初回インストール時は docker グループへの追加が発生するため、**イメージビルドは再起動後の `verify-setup.sh` に任せます**。

### 非対話モード・CLI オプション

```bash
./setup.sh -y                     # 検出結果に基づき自動判断（CI 向け）
./setup.sh --skip-docker          # Docker スタックをスキップ（対話を上書き）
./setup.sh --skip-zenoh           # ホスト zenoh をスキップ
./setup.sh --rebuild              # Docker イメージを強制再ビルド
./setup.sh --no-rebuild           # 既存イメージがある場合は再ビルドしない
```

### 初回セットアップの手順

初回 `./setup.sh` では Docker 利用のためにユーザを `docker` グループへ追加します。
この変更は **再起動後に反映** されます（ログアウトだけでは不十分なことが多い）。
反映前は `docker` コマンドが sudo なしで使えないため、**同じ実行内ではイメージをビルドできません**
（パッケージのインストールは sudo で行うため、こちらは問題なく完了します）。

```bash
cd awsim_ros_bridge
chmod +x setup.sh scripts/*.sh run_docker.sh
./setup.sh
sudo reboot
cd awsim_ros_bridge
./scripts/verify-setup.sh   # イメージビルド + 環境確認
```

`verify-setup.sh` は Docker イメージがない場合に自動でビルドし、その後すべての項目を確認します。

すでに docker グループに入っている場合（Autoware 構築済みなど）は再起動不要で、
`setup.sh` 完了時にイメージまでビルドされることがあります。その場合も最後に `verify-setup.sh` で確認してください。

## 起動手順

起動順: **ホスト bridge → AWSIM コンテナ → コンテナ内 bridge → Autoware**

### Autoware 研修環境（jazzy-training）を使う場合

`jazzy-training` の CycloneDDS 設定は **ホスト上の Jazzy ノードが動くターミナルすべて** で必要です。
具体的には **ホスト bridge** と **Autoware 起動** のターミナルで `env.sh` を source してください。
コンテナ内（Humble / AWSIM / コンテナ bridge）は対象外です。

```bash
sudo ip link set lo multicast on
source /path/to/autoware/jazzy-training/env.sh
```

> **注意:** ROS トピックが意図しないネットワークインターフェースへ漏れないよう、上記 `env.sh` で `lo` 限定の CycloneDDS 設定を使うことを推奨します。

### 1. ホスト（Jazzy）で listener bridge を起動

```bash
cd awsim_ros_bridge
source /path/to/autoware/jazzy-training/env.sh   # 研修環境の場合
./scripts/start-host-bridge.sh
```

別ターミナルで動かす想定です。`ROS_DOMAIN_ID` を変える場合:

```bash
ROS_DOMAIN_ID=0 ./scripts/start-host-bridge.sh
```

### 2. AWSIM 用コンテナを起動し、AWSIM を起動

```bash
./run_docker.sh /path/to/AWSIM
```

コンテナ内:

```bash
./AWSIM*.x86_64
```

### 3. コンテナ内で client bridge を起動

別シェルからコンテナに入るか、コンテナ内の別ターミナルで:

```bash
docker exec -it <container_id> /bin/bash
/scripts/start-container-bridge.sh
```

`run_docker.sh` は `--network host` を使うため、接続先は `127.0.0.1:7447` です。

### 4. ホストでトピック確認 → Autoware 起動

```bash
source /opt/ros/jazzy/setup.bash
source /path/to/autoware/jazzy-training/env.sh   # 研修環境の場合
ros2 topic list
ros2 topic echo /sensing/imu/tamagawa/imu_raw
```

確認できたら Autoware（e2e simulator 等）を起動してください。

## LiDAR（UDP）

LiDAR の UDP パケットは Zenoh とは別経路でホストに届きます。追加のブリッジ設定は不要です。
AWSIM が UDP 送信モードであること、および Autoware 側が UDP 受信に設定されていることを確認してください。

## トラブルシューティング

| 症状 | 対処 |
|------|------|
| `docker: permission denied` | 再起動後に `verify-setup.sh` を再実行 |
| ホストでトピックが見えない | 手順 1 のホスト bridge が先に起動しているか確認 |
| `Failed to parse type hash`（WARN） | Humble ↔ Jazzy 接続時の既知警告。多くの場合は動作に影響しません |
| Autoware 起動後に DDS エラー | CycloneDDS の `ParticipantIndex` / `lo` マルチキャスト設定を確認 |

## 参考リンク

- [zenoh-plugin-ros2dds（インストール）](https://github.com/eclipse-zenoh/zenoh-plugin-ros2dds#linux-debian)
- [Docker Engine（Ubuntu）](https://docs.docker.com/engine/install/ubuntu/)
- [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)

## ファイル構成

```
awsim_ros_bridge/
├── setup.sh
├── run_docker.sh
├── config/bridge.json5
├── docker/Dockerfile
└── scripts/
    ├── verify-setup.sh
    ├── start-host-bridge.sh
    └── start-container-bridge.sh
```
