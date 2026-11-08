# RocketMQ 原生部署：单机、双机双主、三机三副本

本目录用于交付给私有化项目部署和运维人员。以 Apache RocketMQ **5.5.1**、**JDK 17**、**CentOS Linux 8 / Bash 4+** 为编写基线，使用官方二进制包，不使用容器。Ubuntu 暂未纳入本次脚本适配范围。

**交付状态：文件已编写，未在 Linux 执行安装、启动或故障演练，未经过生产压测。** 当前工作环境是 Windows 11，用户要求后续到 Linux 再验证。原始讨论保留在 [介绍文档](docs/介绍RocketMQ消息队列.md)，实施以本目录新文档和模板为准。

## 选择场景

| 目录 | 机器数 | 消息存储方式 | 一台机器故障 | 适用目标 |
|---|---:|---|---|---|
| [standalone](standalone/README.md) | 1 | 一个 Master、一份数据 | 消息服务暂停 | 小规模一体化、接受单点 |
| [dual-master](dual-master/README.md) | 2 | 两个独立 Master，各自存储不同消息 | 存活节点继续服务；故障节点消息等待恢复 | 成本有限，允许部分消息延迟 |
| [three-node-ha](three-node-ha/README.md) | 3 | 一个副本组、三份数据，Controller 自动选主 | 满足同步和仲裁条件时，两台继续收发 | 同时关注服务连续性和数据保护 |

双机方案已经按最新决策调整，**不部署复制、不部署 Controller，不使用原讨论中的“双副本保护后人工降级”方案**。双机两份独立数据不是互相备份。

## 阅读及执行顺序

1. 阅读所选场景的 README，确定节点身份和 IP。
2. 阅读 [共同安装与运维说明](common/操作说明.md)，准备 JDK、系统依赖、网络白名单和安装包。
3. 将整个 `rocketmq/` 目录复制到 Linux；三个场景共用 `common/`，不能只复制一个场景目录。
4. 在所选目录复制 `deployment.env.example` 为 `deployment.local.env`，修改配置。安装脚本接受该文件绝对路径作为第一个参数。
5. 每台机器只安装一个场景的一套实例。执行 `sudo bash install.sh`，再按文档用 `rocketmq` 用户执行 `start.sh`。
6. 完成 [Linux 验收清单](common/Linux验收清单.md)，记录实际结果，再决定上线。

## 文件约定

各场景都有 `install.sh`、`start.sh`、`stop.sh`、`status.sh`、`deployment.env.example` 和 `conf/*.template`。`conf/` 是配置文件样例，`@变量名@` 由安装脚本渲染，**不要直接把模板传给 Java**。安装后得到可直接读取的 `/etc/rocketmq/*.conf` 和 `runtime.env`。

安装器复制共享守护脚本到 `/opt/rocketmq/manage/`；安装后管理脚本不依赖仓库位置。脚本不创建 systemd 服务、不注册开机启动。整个项目的启动入口调用本模块的 start/stop 即可。

`packages/` 和 `*.local.env` 被本目录 `.gitignore` 排除；不要提交安装包、JDK、真实凭据或部署机本地参数。

## 默认配置边界

- Broker 堆为 `4g`；NameServer 为 `256m`；三机另有 Controller `512m`。Broker 直接内存上限初始为 `1g`，不是总内存上限。
- 本地同步刷盘，消息默认保留 168 小时，禁止自动创建业务 Topic 和消费组。所有数值都是可调整的生产基线，不能视为已压测的最佳值。
- 传统 Java Remoting 接入，不启动 Proxy。既有应用曾连接 4.7，实际 Spring Boot starter 和 SDK 版本仍待确认。
- 当前基线依赖受控内网白名单，**未启用应用认证、细粒度授权及 TLS**。对不可信客户端、多租户或有加密要求的环境，需要补齐对应能力后再上线。配置文件不会伪装成已经完成这些工作。
- 双机按无严格顺序依赖设计，业务侧仍待确认。默认消息应同步发送、检查结果、失败补偿、消费幂等。

## 依据

核对日期：2026-11-08。脚本针对固定版本编写，升级时应重新核对参数和启动入口。

- [Apache 官方下载页](https://rocketmq.apache.org/download/)：版本和发行包。
- [5.5.1 发布说明](https://rocketmq.apache.org/release-notes/2026/08/20/5.5.1/)：版本变更及旧 Broker DLedger 模式弃用信息。
- [官方多 Master 部署说明](https://rocketmq.apache.org/docs/4.x/deployment/01deploy/)：双机方案的基本模型。
- [5.5.1 Controller 部署文档](https://github.com/apache/rocketmq/blob/rocketmq-all-5.5.1/docs/en/controller/deploy.md)：复制、同步集和选主参数。
- [5.5.1 网络配置源码](https://github.com/apache/rocketmq/blob/rocketmq-all-5.5.1/remoting/src/main/java/org/apache/rocketmq/remoting/netty/NettyServerConfig.java)：`bindAddress`。
- [5.5.1 Broker 启动脚本](https://github.com/apache/rocketmq/blob/rocketmq-all-5.5.1/distribution/bin/mqbroker)：Java 主类与日志配置入口。

本方案直接启动同一 Java 主类，显式设置 JVM 参数，以避免官方脚本默认的大堆和直接内存设置挤占共享机器资源；这部分自定义启动方式仍需 Linux 实测。
