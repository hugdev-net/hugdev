# Ubuntu 22.04 单机部署 Uptime Kuma

参考[用户提供的安装教程](https://uptimekuma.co/install-uptime-kuma-docker/)，并以[项目官方 Compose](https://github.com/louislam/uptime-kuma/blob/master/compose.yaml)和[官方 README](https://github.com/louislam/uptime-kuma#readme)交叉核对（2026-11-10）。采用官方 `louislam/uptime-kuma:2` 镜像和 Docker Compose v2，不使用教程中的全网卡端口映射。

Uptime Kuma 用于 HTTP/HTTPS、TCP、Ping、DNS 等可用性检查和通知，不是完整的 CPU、内存、磁盘性能采集系统。此部署不需要探针，不挂载 Docker socket 或宿主机根目录，不使用 host 网络和 privileged。

## 安装

在目标 Ubuntu 22.04 上，将整个目录复制到本机后执行：

```bash
cd deploys/uptimekuma
bash install.sh
```

使用具有 sudo 权限的普通用户即可，脚本会在必要时提示输入该用户密码，无需先切换 root 或加入 docker 组。完全没有 sudo 权限的普通用户不能安装系统软件或创建系统数据目录。

脚本会检查系统版本；Docker 缺失时从 Ubuntu 软件源安装 `docker.io` 并启动服务；Compose 缺失时按现有 Docker 来源安装相应 v2 插件。Ubuntu 软件源需启用 universe；已有 Docker CE 则需保留其软件源。已有 Docker 若未启动，请管理员先执行 `sudo systemctl start docker`。安装需要能访问 apt 软件源和 Docker Hub；脚本不自动更换软件源、代理或防火墙配置。已有自定义 Docker context/DOCKER_HOST 的环境应先确认管理的是本机系统 Docker，而非远程主机。

然后脚本创建持久化目录、拉取镜像、启动服务。重复执行不会删除原有数据库和管理员信息，但会拉取 `:2` 标签的新镜像，因此重复安装也可能更新版本。正式环境可把 Compose 的 image 固定为验证过的具体版本或 digest，升级前先备份。

## 访问与首次设置

宿主机入口只有 **`127.0.0.1:3001`**，不发布 IPv6 或公网地址。容器内部仍监听容器网络地址供 Docker 转发；不要把应用内部监听地址设置为容器自己的 127.0.0.1，否则发布端口无法正常转发。

远程电脑通过 SSH 隧道访问：

```bash
ssh -N -L 3001:127.0.0.1:3001 user@ubuntu-host
# 本机浏览器打开 http://127.0.0.1:3001
```

首次打开页面创建管理员账号和强密码，再添加监控项及通知渠道，并发送测试通知。本方案不预设管理员密码。可在设置中开启双因素认证；保持登录保护，不因使用回环地址而关闭认证。同机用户及拥有 Docker 权限的人仍可能访问服务，回环绑定不能替代主机权限控制。

## 数据位置

```text
/data/monitor/uptimekuma/
└── data/                     # 完整绑定到容器 /app/data
    ├── ...                   # 应用数据库、附件、上传内容等，具体文件由应用管理
    └── logs/
        └── uptime-kuma.log    # 应用标准输出和错误日志
```

应用使用默认本地 SQLite 存储，无需外部数据库。必须使用本地磁盘目录，官方不支持 NFS 等网络文件系统。应用运行数据和文件日志均在上述目录，脚本不创建命名卷或匿名数据卷。镜像、容器元数据和容器可写层依然属于 Docker 引擎自身存储，位于其 data-root；不为单个应用修改全机 Docker 存储位置。

为了把运行日志也保存在指定目录，Compose 保留官方 dumb-init 入口，通过 `exec node ... >> ... 2>&1` 追加日志，并关闭 Docker 日志驱动。**`docker compose logs` 不提供本服务日志**，请使用下面的 tail 命令。日志不会自动轮转，需要定期按下述步骤归档和清理，避免占满磁盘。

## 监控目标地址

容器内的 `localhost` / `127.0.0.1` 指 Uptime Kuma 容器本身，不是 Ubuntu 宿主机。监控其他容器时使用可路由地址，或由管理员设计共享 Docker 网络；监控本机其他服务时，该服务需要有容器可访问的受控地址。

特别注意：当前 Netdata/Zabbix 等若仅监听宿主机 127.0.0.1，桥接网络中的 Kuma 无法直接访问。加一个 host-gateway 名称也不能让它访问只绑定回环地址的服务。本方案保持入站暴露范围，不自动扩大其他服务监听范围；是否调整网络应在确定监控目标后另行设计。

同机 Kuma 无法在宿主机关机或断网时继续发送告警；这类告警需要另一台机器或外部监测点。

## 检查与日常操作

所有命令均在本目录执行：

```bash
sudo docker compose -p uptimekuma -f docker-compose.yml ps
sudo docker compose -p uptimekuma -f docker-compose.yml port uptime-kuma 3001
curl -I http://127.0.0.1:3001/
sudo tail -n 100 -f /data/monitor/uptimekuma/data/logs/uptime-kuma.log
```

确认端口映射为 `127.0.0.1:3001`，镜像自带健康检查最终变为 healthy；首次启动健康检查可能需要数分钟。如果一直不健康或反复重启，检查文件日志以及数据目录的写权限。浏览器可登录、添加监控项后产生连续检查记录、测试通知成功，才算完成实际验收。还应从另一台机器确认无法通过 Ubuntu 公网 IP 直接访问 3001。

```bash
# 重启；停止并删除容器（均保留宿主机数据目录）
sudo docker compose -p uptimekuma -f docker-compose.yml restart
sudo docker compose -p uptimekuma -f docker-compose.yml down
# 使用已有镜像再次启动
sudo docker compose -p uptimekuma -f docker-compose.yml up -d
```

备份应先停止服务，再备份整个 data 目录，保留属主和权限。示例将备份也保存于本应用目录中；正式备份还需另存到独立介质，避免同盘故障一起丢失：

```bash
sudo docker compose -p uptimekuma -f docker-compose.yml stop
sudo mkdir -p /data/monitor/uptimekuma/backups
sudo tar -C /data/monitor/uptimekuma -czpf "/data/monitor/uptimekuma/backups/data-$(date +%Y%m%d-%H%M%S).tar.gz" data
sudo docker compose -p uptimekuma -f docker-compose.yml start
```

日志轮转可在停机维护时执行（归档文件需要自行定期清理）：

```bash
sudo docker compose -p uptimekuma -f docker-compose.yml stop
sudo mv /data/monitor/uptimekuma/data/logs/uptime-kuma.log "/data/monitor/uptimekuma/data/logs/uptime-kuma-$(date +%Y%m%d-%H%M%S).log"
sudo docker compose -p uptimekuma -f docker-compose.yml start
```

更新先备份，再执行 `bash install.sh`。跨大版本应按官方升级说明操作，数据库迁移后仅回退镜像不保证可用；恢复时应使用配套备份和相同镜像版本。备份内可能包含通知凭据，应限制读取权限。

本目录交付配置和脚本，静态检查不能替代 Ubuntu 22.04 上实际拉取镜像、启动和通知验收。
