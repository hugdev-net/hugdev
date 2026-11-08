# 场景三：三机三副本，Controller 自动切换

## 部署概念

三台机器各运行一个 NameServer、独立 Controller 和 Broker。三个 Broker 使用相同 `brokerName=broker-ha`，组成一个消息副本组：任一时刻一台 Master 负责写，另外两台复制数据。并不是三台各保存不同分片。

三个 Controller 组成 Raft 仲裁组，负责 Broker 主节点选择和角色变更；它们保存的是控制元数据。Broker 的消息复制与 Controller 的 Raft 是不同机制。这里使用 Controller 的 DLedger Raft，未使用已经弃用的旧 Broker DLedger 消息存储模式。

```mermaid
flowchart TB
    APP[业务应用：配置三个 NameServer] --> NS[NameServer A / B / C：路由]
    APP --> M[当前 Master Broker]
    M --> R1[副本 Broker 1]
    M --> R2[副本 Broker 2]
    CT[Controller A / B / C：多数派仲裁] -. 角色管理 .-> M
    CT -. 角色管理 .-> R1
    CT -. 角色管理 .-> R2
```

选择独立 Controller 便于分别守护、排障和按阶段启动，代价是每台多一个 JVM；不将 Controller 嵌入 NameServer。

## 节点规划

| 机器 | 示例 IP | NODE_ID | Controller ID | Broker 名称 |
|---|---|---|---|---|
| A | 10.10.1.11 | A | n0 | broker-ha |
| B | 10.10.1.12 | B | n1 | broker-ha |
| C | 10.10.1.13 | C | n2 | broker-ha |

Broker 身份和主从角色由 Controller 协调并持久化；模板不人为将三个节点都指定为固定 Master。配置中的初始 `brokerRole=SLAVE` 不能用来判断运行时角色，应查询实际选主状态。

每台独立数据盘保存完整一份消息，同时保留各自 Controller 元数据。默认 Broker 堆 4GB、NameServer 256MB、Controller 512MB，另计堆外和文件缓存。

## 同时考虑可用性与数据保护

关键参数见本目录 `conf/broker.conf.template` 与 `controller.conf.template`：

```properties
# Broker
enableControllerMode=true
allAckInSyncStateSet=true
minInSyncReplicas=2
inSyncReplicas=2
flushDiskType=SYNC_FLUSH
syncFromLastFile=false
asyncLearner=false

# Controller
enableElectUncleanMaster=false
```

`allAckInSyncStateSet=true` 要求当前同步集合中的所有副本确认；此时 `inSyncReplicas` 不控制实际 ACK 数，显式写 2 便于审阅，实际下限由 `minInSyncReplicas=2` 约束。健康时同步集预期有三台；故障一台后，同步集调整并剩余两台保持同步，继续按两个副本收发。不能把最少副本数设为 3 后还承诺故障一台照常写。

禁止从同步集外强行选主，避免为追求快速恢复而选中落后数据节点。同步集少于两台时拒绝新消息写入，不自动降为单副本。本次不提供绕过这一约束的应急降级按钮。

Controller 需要多数派，消息写入也需要满足同步集条件。故障发现、选主、同步集变化和客户端刷新都需要时间，所以**目标是单节点故障后自动恢复收发，不是故障瞬间零超时**。主节点复制确认、本地同步刷盘和所有副本同时落到物理介质也不是同一承诺；仍需结合存储硬件、掉电行为、发送结果和故障演练评估持久性。三副本不代替独立备份。

## 安装及跨机分阶段启动

1. 按 [共同操作说明](../common/操作说明.md)准备依赖、数据盘和可信安装包。
2. 将完整 `rocketmq/` 目录复制到 A/B/C，在每台的本场景目录复制并修改本地参数。

```bash
cd /srv/deploy/rocketmq/three-node-ha
cp deployment.env.example deployment.local.env
vi deployment.local.env
# 三台 IP_A/IP_B/IP_C 完全一致；NODE_ID 分别为 A/B/C。
sudo bash install.sh
```

3. 配置网络：NameServer 9876、Broker 10911/实际存在的10909允许授权业务和管理来源；10912只允许三台节点互访；9878只允许三个 Controller、Broker 节点和管理来源。验证后，三台 `/etc/rocketmq/runtime.env` 设置确认项为 yes。
4. **先在 A/B/C 三台都启动 NameServer**：

```bash
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/start.sh namesrv
```

5. **在三台启动 Controller**，在多个终端尽量连续执行，不等待第一台独自完成选举：

```bash
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/start.sh controller
```

第一台可能先等待多数派，start 超时会返回失败但保留守护；继续启动其他两台后，再查询三台 status 和 Controller 元数据。不要将第一台 start 超时当作需要清空 Controller 数据。

6. Controller 多数派形成后，**在三台启动 Broker**：

```bash
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/start.sh broker
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/status.sh
```

最初只有一个 Broker 在线时，新消息因最小同步副本数不足而失败是预期保护行为。等待第二、第三个 Broker 加入，确认同步集后再创建业务资源和开放流量。

## 查询实际主节点与同步集

先按 [共同说明](../common/操作说明.md)定义 `admin` Bash 数组，然后：

```bash
NS='10.10.1.11:9876;10.10.1.12:9876;10.10.1.13:9876'
"${admin[@]}" getControllerMetaData -a 10.10.1.11:9878
"${admin[@]}" getSyncStateSet -a 10.10.1.11:9878 -b broker-ha
"${admin[@]}" clusterList -n "$NS"
"${admin[@]}" updateTopic -n "$NS" -c PrivateMQ -t AcceptanceTopic -r 4 -w 4
"${admin[@]}" updateSubGroup -n "$NS" -c PrivateMQ -g AcceptanceConsumer
"${admin[@]}" topicRoute -n "$NS" -t AcceptanceTopic
```

确认仅一个有效 Master、健康时三个副本进入同步集，再用业务客户端发送和消费。应用配置三个 NameServer，Broker 接管由服务端处理，应用仍需处理重试、超时和重复消息。

## 故障与恢复

| 状态 | 预期处理 |
|---|---|
| 一个 Slave 所在机器故障 | Controller 多数派仍在，剩余两个 Broker 满足同步要求后继续写 |
| Master 所在机器故障 | Controller 从符合条件的副本选主；路由刷新后恢复收发，期间可能超时 |
| 仅剩一台机器 | 无 Controller 多数派，消息副本也不足；不承诺可用，拒绝降级写 |
| 三个 Controller 中仅一个退出 | 剩余多数派应维持控制能力，需告警修复 |
| 网络分区、磁盘满或副本落后 | 根据实际仲裁和同步集判断；不能只凭三台进程都在就认为可写 |

恢复原节点前确认本地数据盘正确、节点 IP/Controller ID 未改变，保留原 store、身份文件、epoch 和 Controller 元数据，再启动并等待追平。不要把旧节点强制指定为 Master、不要打开 unclean election，也不要手工复制其他节点的身份文件。

计划维护一次仅一台：确认另外两台及控制多数派健康 → 停本机服务 → 维护 → 启动追平 → 确认同步集恢复三台 → 再维护下一台。整组停止时先停所有业务客户端和 Broker，再停止 Controller、NameServer。

## 上线验收

必须实测 A/B/C 任意一台整机失联、当前 Master 退出、从节点退出、恢复追平和连续重启；验证已确认成功发送的消息、消费幂等、客户端超时及业务补偿。参见 [Linux 验收清单](../common/Linux验收清单.md)。本次未运行这些步骤，不将设计目标写成已验收结果。
