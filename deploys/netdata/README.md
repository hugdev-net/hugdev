# Netdata 宿主机监控（Docker）

本目录按 [Netdata 官方 Docker 部署文档](https://github.com/netdata/netdata/blob/master/packaging/docker/README.md)
编写（核对日期：2026-11-10）。用于一台原生 Linux 宿主机的本地监控，不要求接入 Netdata Cloud。采用官方完整采集挂载和权限，镜像默认
`netdata/netdata:stable`。

## 它监控的是谁，为什么容器可以监控宿主机？

**可以监控 Linux 宿主机，而不只是 Netdata 容器。** 容器与宿主机共用 Linux 内核；隔离决定容器默认能看见什么。本方案主动开放相关宿主机视图，Netdata
采集器通过内核导出的统计文件获取指标，而不是必须直接访问物理 CPU 或内存芯片。

| 指标或功能       | 数据来源及本方案的作用                                                              |
|-------------|--------------------------------------------------------------------------|
| CPU 使用率、负载  | 宿主机 `/proc` 挂到 `/host/proc`，读取内核 CPU 时间等统计                               |
| 内存、交换空间     | 同一宿主机 `/proc` 中的内存统计；不同于容器自身的 cgroup 内存限制                                |
| 网络吞吐、包数、错误  | `network_mode: host` 共享宿主机网络命名空间，避免只看到容器虚拟网卡                             |
| 磁盘 I/O、设备信息 | 宿主机 `/proc`、`/sys`；根目录挂到 `/host/root` 用于文件系统挂载点和空间采集，`rslave` 接收宿主机新增子挂载 |
| 进程、用户资源使用   | `pid: host` 提供宿主机进程视图，passwd/group 挂载提供用户及组名称                            |
| 容器资源和名称     | `/sys` 的 cgroup 统计及 Docker socket，分别用于资源统计和 Docker 信息查询                  |
| 服务发现、网络连接视图 | 官方方案使用 `SYS_PTRACE`、`SYS_ADMIN` 支持相关插件；具体插件仍受内核和系统配置影响                   |

Docker 安装方式并不自动保证完整的宿主机视图；必须配合这些挂载和命名空间设置。CPU 利用率、内存、网络 I/O
是系统性能指标；温度、风扇、SMART、GPU 等依赖硬件、驱动及额外采集器，不能承诺默认全部可见。应用业务指标通常也需要配置对应采集器。

**范围：** 虚拟机里的 Linux 只能看到该虚拟机的资源。Windows/macOS Docker Desktop 的 Linux 容器通常看到其 Linux 虚拟机，不是完整的
Windows/macOS 物理宿主机。本方案不用于这类环境，也不支持 rootless Docker。

## 安装与启动

前提：目标 Linux 已安装 Docker Engine、Compose v2，当前用户可访问 Docker daemon。按官方方案需要 `/run/dbus`
等路径；精简系统缺失时脚本会停止，请先确认对应功能需求和系统环境。

将本目录复制到目标机器，进入目录执行：

```bash
bash deploy.sh config   # 检查 Compose 配置
bash deploy.sh up       # 拉取镜像并启动
bash deploy.sh status
bash deploy.sh logs
```

默认显示宿主机 hostname。可以在启动前设置 `NETDATA_HOSTNAME` 和 `NETDATA_IMAGE`；生产环境建议把后者设为已验证的版本或
digest，并在后续操作中保持一致。stable 是可变标签。

```bash
export NETDATA_HOSTNAME="monitor-node-01"
export NETDATA_IMAGE="netdata/netdata:stable"
bash deploy.sh up
```

访问 `http://宿主机IP:19999`。host 网络模式不需要、也不应添加 ports
映射。默认端口可能对宿主机网络开放，部署前通过防火墙限制为管理网/VPN；不要把未配置访问保护的面板直接暴露到公网。远程也可使用
SSH 隧道：

```bash
ssh -L 19999:127.0.0.1:19999 user@宿主机IP
# 随后在本机访问 http://127.0.0.1:19999
```

## 验收：不能只看容器是否启动

```bash
curl -fsS http://127.0.0.1:19999/api/v1/info
docker inspect netdata --format '{{.HostConfig.NetworkMode}} {{.HostConfig.PidMode}}'
docker exec netdata head /host/proc/meminfo
free -b
ip -s link
```

检查网络和 PID 均输出 host；对照面板的总内存、CPU 核数和网卡名称是否与宿主机一致（采样时刻不同会造成数值变化）。观察正常业务负载变化时的
CPU、磁盘及网络曲线，结合日志确认采集器无持续权限错误。可再用 `vmstat 1`、`iostat -xz 1` 对照，后者通常需安装
sysstat。容器运行成功不代表每种硬件传感器均已采集。

## 运维、数据与权限

```bash
bash deploy.sh update  # 显式拉取并应用镜像更新
bash deploy.sh down    # 停止并删除容器，保留配置和历史数据卷
```

固定 Compose 项目名为 netdata，使用以下宿主机目录进行可读写挂载：

| 宿主机目录                                 | 容器目录                 | 用途          |
|---------------------------------------|----------------------|-------------|
| `/data/monitor/netdata/netdataconfig` | `/etc/netdata`       | 配置          |
| `/data/monitor/netdata/netdatalib`    | `/var/lib/netdata`   | 节点状态和持久化数据库 |
| `/data/monitor/netdata/netdatacache`  | `/var/cache/netdata` | 缓存和存储引擎相关数据 |

脚本在 `up`、`update` 时自动创建三个目录。如果没有权限，请先执行
`sudo mkdir -p /data/monitor/netdata/{netdataconfig,netdatalib,netdatacache}`。保留官方镜像默认启动用户，由入口脚本初始化目录权限，不要使用
`chmod 777`。

备份时先停止容器，再备份整个 `/data/monitor/netdata/`，保留文件所有者和权限。`down`
不删除这些目录。可以直接查看宿主机配置文件；数据库文件不能当作文本编辑。修改配置也可以执行
`docker exec -it netdata /etc/netdata/edit-config netdata.conf`，完成后 `docker restart netdata`。升级前备份目录并记录原镜像
digest，回退镜像不保证能回退数据格式。

如果此前已用旧版命名卷启动，切换挂载不会自动迁移数据。先停止旧容器，将原三个卷的内容分别复制到对应目录并保留所有者和权限，再用新配置启动；确认配置和历史数据正常后再处理旧卷。

这些权限意味着该容器属于高信任组件：`SYS_ADMIN` 和 AppArmor unconfined 放宽隔离；宿主机根目录和日志虽只读，仍允许读取敏感信息。
**Docker socket 的 `:ro` 只限制挂载层文件写入，不能把 Docker API 变成只读接口**，其访问能力应按宿主机管理权限看待。基础
CPU/内存采集不依赖所有扩展权限，但删减后部分功能会丢失，应逐项验证。本目录沿用官方完整方案，不使用
privileged，也不在脚本中修改防火墙或自动删除数据。

本目录只交付配置和脚本；实际目标 Linux 上的启动、端口访问、指标完整性需要按上述步骤验收。
