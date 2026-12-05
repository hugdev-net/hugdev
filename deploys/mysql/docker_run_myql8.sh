#!/usr/bin/env bash
set -euo pipefail
umask 077

die() {
  printf '错误：%s\n' "$*" >&2
  exit 1
}

# 全新单实例部署。脚本拒绝复用已有数据目录或同名容器。
PROJECT_NAME=${PROJECT_NAME:-app}
SETUP_PATH=${SETUP_PATH:-/opt/$PROJECT_NAME}
MYSQL_PATH=${MYSQL_PATH:-$SETUP_PATH/mysql}
MYSQL_IMAGE=${MYSQL_IMAGE:-mysql:8.4.13.1}
MYSQL_BIND_IP=${MYSQL_BIND_IP:-127.0.0.1}
MYSQL_PORT=${MYSQL_PORT:-3306}
MYSQL_MEMORY_MIB=${MYSQL_MEMORY_MIB:-2048}
MYSQL_REDO_MIB=${MYSQL_REDO_MIB:-512}
MYSQL_MAX_CONNECTIONS=${MYSQL_MAX_CONNECTIONS:-100}
MYSQL_BINLOG_EXPIRE_SECONDS=${MYSQL_BINLOG_EXPIRE_SECONDS:-604800}
# 供同宿主机的应用容器通过自定义 Docker 网络访问。
MYSQL_NETWORK=${MYSQL_NETWORK:-}

container_name=${PROJECT_NAME}_mysql8
data_dir=$MYSQL_PATH/data
config_dir=$MYSQL_PATH/conf
config_file=$config_dir/production.cnf
secret_file=$MYSQL_PATH/root-password

validate_uint() {
  local name=$1 min=$2 max=$3 value=${!1}
  [[ $value =~ ^[1-9][0-9]{0,8}$ ]] && (( value >= min && value <= max )) ||
    die "$name 必须是 $min 到 $max 之间的整数"
}

validate_uint MYSQL_PORT 1 65535
validate_uint MYSQL_MEMORY_MIB 1024 999999999
validate_uint MYSQL_REDO_MIB 64 131072
validate_uint MYSQL_MAX_CONNECTIONS 1 100000
validate_uint MYSQL_BINLOG_EXPIRE_SECONDS 3600 999999999
[[ $container_name =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]+$ ]] || die 'PROJECT_NAME 无法用作 Docker 容器名称'
[[ $MYSQL_PATH == /* && $MYSQL_PATH != *:* && $MYSQL_PATH != *,* ]] ||
  die 'MYSQL_PATH 必须是绝对路径，且不能包含冒号或逗号'

# 缓冲池使用容器内存预算的一半，给连接、临时表和其他开销留空间。
buffer_pool_mib=$(( MYSQL_MEMORY_MIB / 2 ))
host_memory_mib=$(awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)
(( MYSQL_MEMORY_MIB < host_memory_mib )) ||
  die "MYSQL_MEMORY_MIB 必须小于宿主机总内存 ${host_memory_mib} MiB"

docker info --format '{{.ServerVersion}}' >/dev/null
network_args=()
if [[ -n $MYSQL_NETWORK ]]; then
  docker network inspect "$MYSQL_NETWORK" >/dev/null
  network_args=(--network "$MYSQL_NETWORK")
fi

mkdir -p -- "$MYSQL_PATH"
exec 9>"$MYSQL_PATH/.deploy.lock"
flock -n 9 || die "同一目录正在部署：$MYSQL_PATH"
if docker container inspect "$container_name" >/dev/null 2>&1; then
  die "容器已存在：$container_name"
fi

mkdir -p -- "$config_dir" "$data_dir"
data_entry=$(find "$data_dir" -mindepth 1 -maxdepth 1 -print -quit) ||
  die "无法检查数据目录，请确认目录权限和原有实例状态：$data_dir"
[[ -z $data_entry ]] || die "数据目录已有内容，请按迁移流程处理：$data_dir"

# 首次生成后保留密码，以便初始化失败时排查。宿主机密码文件权限为 600。
if [[ ! -e $secret_file && ! -L $secret_file ]]; then
  root_password=$(openssl rand -hex 32)
  (set -o noclobber; printf '%s\n' "$root_password" > "$secret_file")
  unset root_password
fi
[[ -f $secret_file && ! -L $secret_file && -s $secret_file &&
   $(stat -c '%a' -- "$secret_file") == 600 ]] ||
  die "密码文件必须是权限为 600 的非空普通文件：$secret_file"
# 镜像入口脚本会将初始密码用于 SQL，约束为生成器使用的安全字符格式。
[[ $(< "$secret_file") =~ ^[a-f0-9]{64}$ ]] || die "密码文件格式有误：$secret_file"

cat > "$config_file" <<MYSQL_CNF
[client]
default-character-set=utf8mb4

[mysqld]
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_ci
default-time-zone=SYSTEM
log_timestamps=SYSTEM

require_secure_transport=ON
local_infile=OFF
mysqlx=OFF

innodb_buffer_pool_size=${buffer_pool_mib}M
innodb_redo_log_capacity=${MYSQL_REDO_MIB}M
max_connections=${MYSQL_MAX_CONNECTIONS}
innodb_flush_log_at_trx_commit=1
sync_binlog=1
log_bin=/var/lib/mysql/mysql-bin
binlog_expire_logs_seconds=${MYSQL_BINLOG_EXPIRE_SECONDS}

# 默认使用 Performance Schema 查询聚合定位慢 SQL。
# 临时开启慢日志时，同时管理数据目录下的 mysql-slow.log。
slow_query_log=OFF
slow_query_log_file=/var/lib/mysql/mysql-slow.log
long_query_time=1
log_queries_not_using_indexes=OFF
MYSQL_CNF
chmod 644 -- "$config_file"

docker run -d \
  --name "$container_name" \
  "${network_args[@]}" \
  --publish "$MYSQL_BIND_IP:$MYSQL_PORT:3306" \
  --memory "${MYSQL_MEMORY_MIB}m" \
  --memory-swap "${MYSQL_MEMORY_MIB}m" \
  --env TZ=Asia/Shanghai \
  --env MYSQL_ROOT_HOST=localhost \
  --env MYSQL_ROOT_PASSWORD_FILE=/run/secrets/mysql-root-password \
  --mount "type=bind,src=$secret_file,dst=/run/secrets/mysql-root-password,readonly" \
  --mount "type=bind,src=$config_file,dst=/etc/mysql/conf.d/production.cnf,readonly" \
  --mount "type=bind,src=$data_dir,dst=/var/lib/mysql" \
  --restart unless-stopped \
  --stop-timeout 120 \
  --log-driver local --log-opt max-size=20m --log-opt max-file=5 \
  --health-cmd 'mysqladmin --protocol=TCP --host=127.0.0.1 --ssl-mode=REQUIRED --connect-timeout=3 ping --silent >/dev/null 2>&1' \
  --health-interval 5s --health-timeout 4s --health-retries 3 --health-start-period 120s \
  "$MYSQL_IMAGE" 9>&- >/dev/null

# 使用 TCP 探测，跳过镜像初始化期间只监听 Unix socket 的临时服务。
for (( attempt=0; attempt<90; attempt++ )); do
  status=$(docker inspect --format '{{.State.Status}} {{.State.Health.Status}}' "$container_name")
  case "$status" in
    'running healthy')
      printf 'MySQL 已就绪：%s (%s:%s)\n' "$container_name" "$MYSQL_BIND_IP" "$MYSQL_PORT"
      printf '初始 root 密码文件：%s\n' "$secret_file"
      exit 0
      ;;
    exited*|dead*) break ;;
  esac
  sleep 2
done

die "MySQL 未在预期时间内就绪，查看 docker logs $container_name 和 docker inspect $container_name"
