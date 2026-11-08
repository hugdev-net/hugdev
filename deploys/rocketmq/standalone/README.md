# 场景一：单机一体化

## 部署概念

应用、NameServer 和 Broker 在同一台物理机。NameServer 提供消息路由；Broker 保存消息并处理收发。只有一份数据，没有选主和跨机复制。服务器或 Broker 不可用时，消息服务暂停；Shell 守护只能尝试拉起退出的 Java，不能弥补机器故障。

```mermaid
flowchart LR
    APP[本机业务应用] --> NS[NameServer 127.0.0.1:9876]
    APP --> MQ[Broker 127.0.0.1:10911]
    MQ --> DISK[本地数据盘：单份消息]
```

默认所有业务客户端都在本机，因此主要服务绑定 Loopback。如果以后增加远程应用，应重新设计内网地址与访问规则，不直接把 127.0.0.1 改成 0.0.0.0。

## 文件及配置

- `deployment.env.example`：安装参数和内存变量。
- `conf/namesrv.conf.template`：NameServer 配置样例。
- `conf/broker.conf.template`：Broker 配置样例，安装时替换变量。
- `install.sh`：校验安装包、安装并生成本机配置。
- `start.sh`、`stop.sh`、`status.sh`：本机生命周期入口，具体实现共用 `../common/`。

初始 Broker JVM 堆 4GB，NameServer 堆 256MB；直接内存、线程栈和 OS 缓存另计。使用 `ASYNC_MASTER` 角色意味着没有等待远端副本，并不等于本地异步刷盘，本地配置仍是 `SYNC_FLUSH`。

## 安装步骤

先阅读 [共同操作说明](../common/操作说明.md)，准备 JDK 17 和依赖，并确认数据盘挂载。

```bash
cd /srv/deploy/rocketmq/standalone
cp deployment.env.example deployment.local.env
vi deployment.local.env
# 保留 NODE_ID=A、IP_A=127.0.0.1，修改 JAVA_HOME、路径和内存预算。
sudo bash install.sh
```

限制非 Loopback 对 9876、10911、10909、10912 的访问，检查 IPv4/IPv6。即使主通信绑定回环，也要检查独立 HA 监听。确认后：

```bash
sudo vi /etc/rocketmq/runtime.env
# NETWORK_ISOLATION_CONFIRMED=yes
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/start.sh
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/status.sh
```

客户端 NameServer 为 `127.0.0.1:9876`。按共同说明创建 Topic 和消费组后，执行真实业务客户端的发送、消费、重启恢复测试。

## 日常操作与故障处理

```bash
# 按整体项目流程先停止业务应用，再停止队列。
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/stop.sh
# 启动时先队列，后业务。
sudo runuser -u rocketmq -- bash /opt/rocketmq/manage/start.sh
```

Java 退出后守护退避重启；机器断电、磁盘损坏、Java 卡死需要额外处理。服务器恢复时，先恢复正确数据盘挂载，再启动原数据目录，检查消费位点并恢复业务。磁盘数据永久损坏时，本方案没有另一份副本可接管。同步刷盘不能代替磁盘可靠性、备份和应用补偿。

默认目标保留 7 天。故障期间或消费积压超过期限，恢复后可能已经缺失过期消息；空间压力也可能提前清理。按实际业务最大延迟调整保留和容量。

## 上线前必须完成

参见 [Linux 验收清单](../common/Linux验收清单.md)。本目录目前只完成编写，未进行 CentOS 8 运行验证、客户端兼容性测试或吞吐验收。
