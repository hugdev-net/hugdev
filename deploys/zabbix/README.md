# Ubuntu 22.04 单机 Zabbix（Docker Compose）

参考 [官方容器安装文档](https://www.zabbix.com/documentation/current/en/manual/installation/install/containers)及 [Zabbix 官方容器仓库 7.0 分支](https://github.com/zabbix/zabbix-docker/tree/7.0)。本方案选择 7.0 LTS 系列与 PostgreSQL 16，不跟随 current 文档的版本自动跨大版本升级。镜像标签 `alpine-7.0-latest` 会更新补丁版本，正式环境应在验证后固定 digest。

服务端、Web、数据库位于 `compose.server.yml`，探针独立位于 `compose.agent.yml`。应用持久化数据和本地产生的配置、密码全部放在 `/data/monitor/zabbix`。Docker 镜像、容器可写层和 Docker 驱动日志属于引擎自身存储，仍在 Docker data-root；本方案不修改整台主机的 Docker 存储位置。容器日志限制为每容器 3 × 10MB。数据库、用户配置和历史指标不依赖可写层保存。

## 普通用户安装

需要可执行 sudo 的普通用户、外网镜像访问能力，以及足够的磁盘空间。普通无 sudo 用户无法创建系统数据目录和安装 Docker。脚本不会把用户加入 docker 组，也不放宽目录到 777。已有 Docker 保持原安装方式；未安装时使用 Ubuntu apt 仓库的 docker.io，Compose 缺失时安装 docker-compose-v2（需启用 Ubuntu universe 仓库并更新软件源）。脚本执行 sudo 时可能提示输入当前用户密码。

```bash
cd deploys/zabbix
bash install-server.sh
bash install-agent.sh
```

这两条命令完成单机组件部署；首次建库需要时间，随后仍需在界面配置监控主机。重复执行保留已有密码、数据库和探针配置，但会拉取当前标签的镜像，等同于补丁更新操作。升级前先备份，不建议无人值守定时执行。

| 服务 | 宿主机入口 |
| --- | --- |
| Web | `127.0.0.1:8080` |
| Server 主动数据接收 | `127.0.0.1:10051` |
| PostgreSQL | 不发布宿主机端口，仅 Compose 网络访问 |
| Agent | 主动上报，不监听 10050 |

服务端容器内部必须监听容器网卡，供同网络的 Web/数据库互通；这里的回环限制指宿主机发布端口，不是把容器内部也绑定到 127.0.0.1。探针用 host 网络连接宿主机 127.0.0.1:10051，独立 Compose 项目不需要共享 Docker 网络。

远程查看通过 SSH 隧道：

```bash
ssh -N -L 8080:127.0.0.1:8080 user@ubuntu-host
# 本机浏览器打开 http://127.0.0.1:8080
```

首次登录 `Admin` / `zabbix`，立即修改默认密码。数据库密码是首次脚本运行时随机生成的，存于 root 专属的 `/data/monitor/zabbix/secrets/server.env`，不输出到终端。Docker 管理员仍能查看容器环境变量，因此必须视为主机管理员权限。

## 配置本机监控

在“数据采集 → 主机”创建主机：技术名称必须为 `ubuntu22-host`（与探针配置 Hostname 完全一致），加入 Linux servers 主机组，关联 **Linux by Zabbix agent active** 模板，启用主机。主动检查不需要开放被动 Agent 接口端口，也不需要配置自动注册。默认预置的 Zabbix server 主机可能尝试被动访问 127.0.0.1:10050；本方案不提供该接口，可禁用该预置主机，避免无关报警。

若要修改技术名称，编辑 `/data/monitor/zabbix/agent/config/zabbix_agentd.conf`，同步修改界面主机名并重启 agent。未来跨机器部署时不能直接使用本回环配置，需重新规划 ServerActive、访问控制及 TLS/PSK。

## 数据目录

| 路径（均在 /data/monitor/zabbix 下） | 内容 |
| --- | --- |
| `server/postgres/` | 数据库、监控配置、历史和趋势、账户信息 |
| `server/data/` | 服务端扩展数据目录，包括脚本、模块、密钥等 |
| `secrets/server.env` | 数据库凭据，root 所有、0600 |
| `agent/config/` | 探针配置 |
| `agent/data/` | 探针运行状态/PID |
| `agent/log/` | 探针文件日志，自动轮转 |

PostgreSQL 镜像首次启动初始化数据目录权限；Zabbix Alpine 镜像使用 UID 1997，脚本按该身份初始化专用可写目录。不要手工递归修改数据库所有权或在线编辑数据库文件。前端界面设置保存在数据库，容器内生成的前端配置由环境变量重建，不需要持久化整个 /etc 或覆盖镜像自带文件。

## 宿主机监控范围与安全

探针共享 host 网络和 PID 视图，可采集宿主机 CPU、内存、网络以及可访问进程的信息，但仍受运行用户和内核限制。根目录只读挂载为 `/hostfs`，用于显式路径检查。**标准文件系统发现/根目录监控仍可能反映容器挂载视图**，不能仅凭挂载根目录就宣称模板能完整监控宿主机各磁盘。可另建主动监控项 `vfs.fs.size[/hostfs,pfree]` 查看宿主机根文件系统剩余百分比；其他分区使用 `/hostfs/实际挂载点`，并用宿主机 df 对照。挂载点发现、传感器、SMART、GPU 和 Docker 容器指标不在本基础方案的保证范围。若要求标准 Linux 模板完整还原宿主机环境，原生安装探针更合适。

本方案不使用 privileged、SYS_ADMIN、SYS_PTRACE 或 Docker socket，禁止 `system.run` 远程命令。共享 PID/网络及根目录可读挂载依然增加信息暴露范围，普通文件权限并不能代替完整安全隔离。仅绑定回环地址减少公网攻击面，不保护来自同机用户或其他高权限容器的访问；应保持系统、Docker 和镜像更新。不要把端口改成 0.0.0.0 后直接公网使用。

## 验收与运维

在本目录运行（以下管理操作通过 sudo 访问 rootful Docker）：

```bash
sudo docker compose -p zabbix-server --env-file /data/monitor/zabbix/secrets/server.env -f compose.server.yml ps
sudo docker compose -p zabbix-server --env-file /data/monitor/zabbix/secrets/server.env -f compose.server.yml logs --tail=100 server web postgres
sudo docker compose -p zabbix-agent -f compose.agent.yml ps
sudo tail -n 100 /data/monitor/zabbix/agent/log/agent.log
curl -I http://127.0.0.1:8080/
sudo ss -lntp | grep -E ':(8080|10050|10051|5432)\b'
```

确认数据库健康、Server 完成 schema 初始化、Web 能登录；检查 Docker 端口映射确实为 127.0.0.1，10050 无监听（ss 不一定显示 Docker NAT 发布端口，应同时检查 compose ps）。在主机“最新数据”确认 CPU、内存、网卡持续更新，并与 `free`、`ip -s link` 和 `df` 对照。出现 host not found 通常是尚未创建主机或 Hostname 不一致；connection refused 可能是 Server 初始化未完成。部署成功不等于业务监控验收完成。

```bash
# 修改探针配置后重启
sudo docker compose -p zabbix-agent -f compose.agent.yml restart agent
# 停止组件，保留 /data 下的持久化数据
sudo docker compose -p zabbix-agent -f compose.agent.yml down
sudo docker compose -p zabbix-server --env-file /data/monitor/zabbix/secrets/server.env -f compose.server.yml down
```

备份时停止两个项目，再对整个 `/data/monitor/zabbix` 做保留属主和权限的备份；恢复使用相同镜像版本，保留 secrets 与数据库配套。改 env 密码不会自动修改已有 PostgreSQL 用户密码。跨大版本升级需要遵循官方数据库升级说明，不能只换标签；数据库升级后回退镜像不等于数据库回退。

本地交付的静态检查不替代 Ubuntu 22.04 上的拉取、初始化和指标验收。
