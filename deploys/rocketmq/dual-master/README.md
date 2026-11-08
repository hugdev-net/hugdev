# 场景二：双机双主，各自单副本

## 部署概念

两台服务器各运行一个 NameServer 和一个独立 Master Broker。两台 Broker 属于同一集群，但名称分别为 `broker-a` 和 `broker-b`，**不复制消息、不互为备份、不参与主从选举**。两台机器都可以独立接受新消息。

前面的业务负载均衡正常时主要将请求交给 A 应用，故障时转到 B 应用。这个应用流量策略与 RocketMQ 队列分配是两回事：即使只有 A 应用在生产消息，客户端也可以按队列把消息发到两台 Broker。

```mermaid
flowchart TB
    LB[业务负载均衡：平时 A，故障时 B] --> AA[A 应用]
    LB -. 接管 .-> AB[B 应用]
    AA --> NA[两个 NameServer：路由发现]
    AB --> NA
    AA --> BA[Broker A：独立 Master]
    AA --> BB[Broker B：独立 Master]
    AB --> BA
    AB --> BB
    BA --> DA[A 数据盘：消息的一部分]
    BB --> DB[B 数据盘：消息的另一部分]
```

图中应用可以跨机收发，不要求永远保持到每台 Broker 的固定连接；具体连接与路由刷新由实际 SDK 管理。本方案不强制“应用只写本机”，不额外编写本机优先选择器。A/B 消费者使用同一消费组、集群消费和一致订阅，可以处理两边的队列。

## 节点规划

| 机器 | 示例 IP | NODE_ID | Broker | 组件 |
|---|---|---|---|---|
| A | 10.10.1.11 | A | broker-a，brokerId=0 | NameServer + Broker |
| B | 10.10.1.12 | B | broker-b，brokerId=0 | NameServer + Broker |

两个 `brokerId=0` 配合不同 Broker 名称表示两个独立 Master。不能把两边 Broker 名称配成相同名称，否则就破坏此模型。`ASYNC_MASTER` 不代表存在异步 Slave，本方案根本没有 Slave；本地仍使用同步刷盘。

## 安装步骤

先准备 [共同前提、安装包和网络规则](../common/操作说明.md)。完整 `rocketmq/` 目录复制到两台机器，分别执行：

```bash
cd /srv/deploy/rocketmq/dual-master
cp deployment.env.example deployment.local.env
vi deployment.local.env
# 两边 IP_A/IP_B 必须相同；A 填 NODE_ID=A，B 填 NODE_ID=B。
# 修改 JAVA_HOME、安装包缓存、内存和数据路径。
sudo bash install.sh
```

每台安装器只操作当前机器，不通过 SSH 部署另一台。安装完成后，放行业务和管理来源到两台的 9876/10911/实际存在的10909，阻止远程访问10912。确认规则及两台互通后，分别修改 `/etc/rocketmq/runtime.env` 的确认项并启动：

```bash
sudo vi /etc/rocketmq/runtime.env
# NETWORK_ISOLATION_CONFIRMED=yes
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/start.sh
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/status.sh
```

应用连接两个 NameServer：

```yaml
rocketmq:
  name-server: "10.10.1.11:9876;10.10.1.12:9876"
  producer:
    group: your-producer-group
```

这只是常见 Spring Boot starter 的形态，实际依赖版本待确认。必须按 [共同说明的管理命令](../common/操作说明.md)在两台在线时创建相同 Topic 和消费组，再查询 topicRoute 确认 `broker-a`、`broker-b` 均有队列。仅配置两个 NameServer，不足以保证故障时可发送到 B。

## 故障行为

| 故障 | 预期行为及前提 |
|---|---|
| A 应用停，A Broker 正常 | B 应用仍可访问两边 Broker，消费两边存量消息 |
| A Broker 停，A 应用仍在 | A/B 应用经路由刷新、SDK 重试后使用 B；期间可能超时 |
| A 整机停 | 业务 LB 转到 B；B 可以继续收发 B 上的消息；A 的存量消息暂不可达 |
| A 恢复，原数据完好 | 以原 IP、名称和数据目录启动；客户端重平衡后继续消费 A 上仍保留的消息 |
| A 磁盘永久损坏 | A 上没有其他副本的消息无法通过 B 恢复 |
| A、B 之间网络分区 | 只有可达 Broker 的消息可处理；不承诺全量消息可达或业务一致性 |

故障时 SDK 未必立即移除不可用路由，发送端必须检查状态、设置有限重试和超时，最终失败交给业务补偿。默认队列分配、指定队列发送、事务、延时和顺序消息的行为不同；不能凭“普通消息能发”推断其他类型都可以无感切换。

消费成功只确认自己处理的消息，不代表另一台已备份。A 上尚未触发的延时消息、事务待决消息、重试/死信也可能因 A 故障延迟；本方案不会把它们迁移到 B。

## 业务适用条件

适用于允许异步任务延迟、消息间无严格顺序依赖的业务。即使无顺序要求，后续流程依赖 A 上一条未消费消息时，部分业务仍可能等待，不能笼统承诺“系统完全无影响”。消费处理必须幂等。

当前“无顺序依赖”是实施假设，业务人员仍待确认。如果确认有同业务键顺序、依赖链、事务或延时要求，应单独评估，而不是直接承诺当前架构满足。

默认保留 168 小时只是初始值。最长故障时间加恢复追积压时间应小于保留窗口，并有充分磁盘余量。旧消息可能因保留期限或空间压力删除，不保证只要机器恢复就必然全部补消费。

## 恢复和验证

先确认原盘挂载及数据完整，保留 Broker 身份、Topic/组元数据和消费进度，再启动故障节点。不要清空 store 或用 B 的数据覆盖 A。检查路由恢复、消费者重平衡、积压下降与业务幂等记录，核对漏消息和死信。故障期间新增的业务资源需在恢复节点补建。

上线前分别演练“只停 A 应用”“停 A Broker”“A 整机失联”“恢复 A”。测试期间把测试消息按实际 Broker 记录，证明 A 的旧消息等待恢复、B 的新消息仍能消费。具体见 [Linux 验收清单](../common/Linux验收清单.md)。当前未执行这些测试。
