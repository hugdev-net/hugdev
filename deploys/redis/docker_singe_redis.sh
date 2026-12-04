#!/usr/bin/env bash
#
# 单机 Docker Redis 部署，面向生产环境的缓存场景。
# 用有 Docker 权限的普通用户执行。默认目录 /opt/app/redis 需可写，
# 也可通过 REDIS_PATH 指定独立目录。PROJECT_NAME 用于生成容器名。
#
# 网络：默认只在宿主机 127.0.0.1:6379 发布端口。跨机器访问时可传入
# HOST_IP=192.168.10.20（换成宿主机实际内网 IPv4），并通过防火墙或
# 安全组仅允许应用服务器访问。容器内 bind 0.0.0.0 用于接收转发流量。
# 当前连接使用密码认证，流量未启用 TLS。
#
# 认证：启用 protected-mode，生成随机密码并写入权限为 0600 的
# redis.conf。密码位于 user default 行中 > 后面的值，脚本不打印密码。
# ACL 默认拒绝命令，仅放行单键、多键、哈希、有序集合、过期管理
# 和客户端连接所需命令。脚本执行、管理命令和全库清空均不开放。
# 当前账号可访问实例内所有键，应用上线前需验证客户端使用的命令。
#
# 容器：配置只读挂载，以普通用户运行，移除 Linux capabilities，
# 并禁止进程获取额外权限。默认使用固定版本镜像，可通过 REDIS_IMAGE
# 指定经过验证的镜像。容器设置为自动重启，主动停止后除外。
#
# 数据：宿主机 data 目录挂载到 /data，启用 AOF，每秒同步。
# 已有同名容器或配置时脚本会退出。已有实例需安排配置迁移，
# 修改宿主机发布地址后需重建容器才能应用新映射。
# 
# 开启 ACL 命令白名单。业务客户端即使通过密码认证，也只能执行明确放行的命令。
#
#    业务用途                放行的代表命令
#   ━━━━━━━━━━━━━━━━━━━━━━  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
#    单键读写、删除和过期    GET、SET、DEL、EXPIRE、TTL
#   ──────────────────────  ────────────────────────────────
#    多键读写                MGET、MSET
#   ──────────────────────  ────────────────────────────────
#    哈希字段读写            HGET、HSET、HMGET、HMSET、HDEL
#   ──────────────────────  ────────────────────────────────
#    有序集合                ZADD、ZRANGE、ZREM、ZRANK
#   ──────────────────────  ────────────────────────────────
#    客户端连接              AUTH、HELLO、PING 等必要命令

set -euo pipefail
umask 077

PROJECT_NAME="${PROJECT_NAME:-app}"
REDIS_PATH="${REDIS_PATH:-/opt/${PROJECT_NAME}/redis}"
# 宿主机发布地址。跨机器访问时填宿主机实际配置的内网 IPv4。
HOST_IP="${HOST_IP:-127.0.0.1}"
REDIS_IMAGE="${REDIS_IMAGE:-redis:8.12.0}"
CONTAINER_NAME="${PROJECT_NAME}_redis"
CONFIG_PATH="${REDIS_PATH}/conf/redis.conf"

RUN_UID="$(id -u)"
RUN_GID="$(id -g)"
if [[ "$RUN_UID" == 0 ]]; then
  echo '请用有 Docker 权限且能写入 REDIS_PATH 的普通用户执行。' >&2
  exit 1
fi
if [[ ! "$HOST_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || "$HOST_IP" == 0.0.0.0 ]]; then
  echo 'HOST_IP 必须是宿主机上具体的 IPv4 地址，例如 127.0.0.1。' >&2
  exit 1
fi

docker info --format '{{.ServerVersion}}' >/dev/null
if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
  echo "容器 ${CONTAINER_NAME} 已存在，请先安排迁移。" >&2
  exit 1
fi

mkdir -p -- "${REDIS_PATH}/data" "${REDIS_PATH}/conf"
if [[ -e "$CONFIG_PATH" || -L "$CONFIG_PATH" ]]; then
  echo "已有配置 ${CONFIG_PATH}，请先确认现有实例及凭据。" >&2
  exit 1
fi

REDIS_PASSWORD="$(openssl rand -hex 32)"
TEMP_CONFIG="$(mktemp "${REDIS_PATH}/conf/.redis.conf.XXXXXX")"
trap 'rm -f -- "$TEMP_CONFIG"' EXIT
cat > "$TEMP_CONFIG" <<EOF_CONFIG
# Docker 将宿主机流量转发到容器网络接口。
bind 0.0.0.0
protected-mode yes
# 只开放缓存命令及常见客户端握手。Redis key 的前缀可用冒号分隔。
user default reset on >$REDIS_PASSWORD ~* -@all +auth +hello +ping +quit +select +client|setname +client|setinfo +get +set +setex +psetex +setnx +mget +mset +msetnx +del +unlink +exists +expire +pexpire +expireat +pexpireat +ttl +pttl +persist +type +hget +hset +hsetnx +hmget +hmset +hgetall +hdel +hexists +hlen +hkeys +hvals +zadd +zrem +zscore +zmscore +zcard +zcount +zrange +zrevrange +zrangebyscore +zrevrangebyscore +zrank +zrevrank +zincrby +getex +msetex +hsetex +hgetex +httl +info

dir /data
appendonly yes
appendfsync everysec
EOF_CONFIG
unset REDIS_PASSWORD
# 原子创建配置，防止并发执行时覆盖密码。
ln -T -- "$TEMP_CONFIG" "$CONFIG_PATH"

docker run -d \
  --name "$CONTAINER_NAME" \
  --publish "${HOST_IP}:6379:6379" \
  --mount "type=bind,source=${REDIS_PATH}/data,target=/data" \
  --mount "type=bind,source=${CONFIG_PATH},target=/usr/local/etc/redis/redis.conf,readonly" \
  --user "${RUN_UID}:${RUN_GID}" \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --restart unless-stopped \
  "$REDIS_IMAGE" redis-server /usr/local/etc/redis/redis.conf

printf '端口映射 %s:6379，密码保存在 %s 的 user default 行中（> 后面的值）。\n' "$HOST_IP" "$CONFIG_PATH"
