#!/usr/bin/env bash
# Invoked by a scenario install.sh. Installs files only; never starts services.
set -Eeuo pipefail
umask 027
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$BASE/.." && pwd)
: "${SCENARIO:?Use a scenario install.sh}"
SETTINGS=${1:-$ROOT/$SCENARIO/deployment.local.env}
[[ -r $SETTINGS ]] || { echo "Copy $ROOT/$SCENARIO/deployment.env.example to $SETTINGS and edit it" >&2; exit 1; }
[[ $EUID == 0 ]] || { echo 'Installation requires root; runtime uses rocketmq user' >&2; exit 1; }
# This file is trusted shell code. Only use a file controlled by the administrator.
source "$SETTINGS"
for cmd in python3 unzip sha512sum flock runuser logger ip timeout; do
    command -v "$cmd" >/dev/null || { echo "Missing prerequisite: $cmd" >&2; exit 1; }
done
[[ -x $JAVA_HOME/bin/java ]] || { echo 'Install JDK 17 and set JAVA_HOME' >&2; exit 1; }
"$JAVA_HOME/bin/java" -version 2>&1 | head -1 | grep -Eq 'version "17[."]' || { echo 'This launcher requires JDK 17' >&2; exit 1; }
[[ $NODE_ID =~ ^[ABC]$ ]] || { echo 'NODE_ID must be A, B or C' >&2; exit 1; }
[[ $SCENARIO != standalone || $NODE_ID == A ]] || exit 1
[[ $SCENARIO != dual-master || $NODE_ID != C ]] || exit 1
VERSION=5.5.1
RUN_USER=rocketmq
MQ_HOME=$INSTALL_DIR/rocketmq-$VERSION
BIN_DIR=$INSTALL_DIR/manage
RUN_DIR=$DATA_DIR/run
export SCENARIO NODE_ID IP_A IP_B IP_C JAVA_HOME BROKER_HEAP BROKER_DIRECT NAMESRV_HEAP CONTROLLER_HEAP
export INSTALL_DIR CONF_DIR DATA_DIR LOG_DIR RUN_DIR MQ_HOME BIN_DIR RUN_USER
export RETENTION_HOURS NETWORK_ISOLATION_CONFIRMED START_TIMEOUT STOP_TIMEOUT
python3 "$BASE/render.py" --check
[[ ! -e $CONF_DIR && ! -e $BIN_DIR && ! -e $MQ_HOME ]] || { echo 'Existing installation detected. Refusing overwrite; see upgrade instructions.' >&2; exit 1; }
NODE_IP=$(python3 "$BASE/render.py" --ip)
ip -o -4 addr show | awk '{print $4}' | cut -d/ -f1 | grep -Fx "$NODE_IP" >/dev/null || { echo "Node IP $NODE_IP is not a local IPv4 address" >&2; exit 1; }
mkdir -p "$PACKAGE_DIR"
archive=rocketmq-all-$VERSION-bin-release.zip
url=https://archive.apache.org/dist/rocketmq/$VERSION
fetch() {
    [[ -s $PACKAGE_DIR/$1 ]] && return
    [[ $OFFLINE != yes ]] || { echo "Offline file missing: $PACKAGE_DIR/$1" >&2; exit 1; }
    command -v curl >/dev/null || { echo 'curl required for downloading' >&2; exit 1; }
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 --connect-timeout 15 \
        --output "$PACKAGE_DIR/$1.part" "$url/$1"
    mv "$PACKAGE_DIR/$1.part" "$PACKAGE_DIR/$1"
}
fetch "$archive"
fetch "$archive.sha512"
python3 - "$PACKAGE_DIR/$archive" <<'PY'
import hashlib, pathlib, re, sys, zipfile
p = pathlib.Path(sys.argv[1])
matches = re.findall(r'(?i)(?<![0-9a-f])[0-9a-f]{128}(?![0-9a-f])', pathlib.Path(str(p)+'.sha512').read_text())
h = hashlib.sha512()
with p.open('rb') as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b''):
        h.update(chunk)
if len(matches) != 1 or h.hexdigest() != matches[0].lower():
    sys.exit('SHA512 mismatch or malformed checksum file; installation aborted')
with zipfile.ZipFile(p) as z:
    for member in z.infolist():
        path = pathlib.PurePosixPath(member.filename)
        if path.is_absolute() or '..' in path.parts or (member.external_attr >> 16) & 0o170000 == 0o120000:
            sys.exit('Unsafe archive member')
print('SHA512 and archive path checks passed')
PY
id "$RUN_USER" >/dev/null 2>&1 || useradd --system --home-dir "$DATA_DIR" --shell /sbin/nologin "$RUN_USER"
[[ $(id -u "$RUN_USER") != 0 ]] || exit 1
mkdir -p "$INSTALL_DIR"
stage=$(mktemp -d "$INSTALL_DIR/.install.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
unzip -q "$PACKAGE_DIR/$archive" -d "$stage"
mapfile -t extracted < <(find "$stage" -mindepth 1 -maxdepth 1 -type d)
[[ ${#extracted[@]} == 1 && -d ${extracted[0]}/lib && -f ${extracted[0]}/bin/mqbroker ]] || { echo 'Unexpected binary archive layout' >&2; exit 1; }
mv "${extracted[0]}" "$MQ_HOME"
chown -R root:root "$MQ_HOME"
chmod -R go-w "$MQ_HOME"
install -d -m 750 -o root -g "$RUN_USER" "$CONF_DIR" "$BIN_DIR"
install -d -m 750 -o "$RUN_USER" -g "$RUN_USER" "$DATA_DIR" "$LOG_DIR" "$RUN_DIR" "$DATA_DIR/store" "$DATA_DIR/controller"
python3 "$BASE/render.py" "$CONF_DIR"
install -m 640 -o root -g "$RUN_USER" "$BASE/logback.xml" "$CONF_DIR/logback.xml"
install -m 750 -o root -g "$RUN_USER" "$BASE/service.sh" "$BIN_DIR/service.sh"
for action in start stop status; do
    printf '#!/usr/bin/env bash\nexport RMQ_CONF_DIR=%q\nexec bash %q %q "$@"\n' "$CONF_DIR" "$BIN_DIR/service.sh" "$action" > "$BIN_DIR/$action.sh"
    chmod 750 "$BIN_DIR/$action.sh"
    chown root:"$RUN_USER" "$BIN_DIR/$action.sh"
done
chown root:"$RUN_USER" "$CONF_DIR/"*
chmod 640 "$CONF_DIR/"*
echo "Installed $SCENARIO node $NODE_ID. No service was started."
free -h
df -h "$DATA_DIR"
echo "Broker heap=$BROKER_HEAP; direct limit=$BROKER_DIRECT (NOT a total RAM limit)."
printf 'Next: verify network rules; then runuser -u %q -- bash %q\n' "$RUN_USER" "$BIN_DIR/start.sh"
