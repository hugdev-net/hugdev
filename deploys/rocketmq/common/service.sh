#!/usr/bin/env bash
# Linux Bash 4+, util-linux flock. Configuration is trusted shell code.
set -Eeuo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CONF=${RMQ_CONF_DIR:-/etc/rocketmq}
source "$CONF/runtime.env"
[[ $(id -un) == "$RUN_USER" ]] || { echo "Run as $RUN_USER" >&2; exit 1; }
umask 027
mkdir -p "$RUN_DIR" "$LOG_DIR"
components=(namesrv broker)
[[ $SCENARIO != three-node-ha ]] || components=(namesrv controller broker)
identity() { awk '{print $22}' "/proc/$1/stat" 2>/dev/null; }
record() { printf '%s %s\n' "$1" "$(identity "$1")" > "$2.tmp"; mv -f "$2.tmp" "$2"; }
alive() {
    local p stamp actual
    [[ -r $1 ]] || return 1
    read -r p stamp < "$1"
    [[ $p =~ ^[0-9]+$ && $stamp =~ ^[0-9]+$ ]] || return 1
    actual=$(identity "$p") || return 1
    [[ $actual == "$stamp" ]] && kill -0 "$p" 2>/dev/null
}
signal_record() { local p stamp; alive "$1" || return 0; read -r p stamp < "$1"; kill -TERM "$p"; }
port_for() { case $1 in namesrv) echo 9876;; controller) echo 9878;; broker) echo 10911;; esac; }
probe() { timeout 2 bash -c 'exec 3<>/dev/tcp/"$1"/"$2"' _ "$NODE_IP" "$(port_for "$1")" 2>/dev/null; }
event() { printf '%s %s\n' "$(date -Is)" "$*"; }
launch_java() {
    local c=$1 heap direct main
    case $c in
        namesrv) heap=$NAMESRV_HEAP; direct=256m; main=org.apache.rocketmq.namesrv.NamesrvStartup;;
        controller) heap=$CONTROLLER_HEAP; direct=256m; main=org.apache.rocketmq.controller.ControllerStartup;;
        broker) heap=$BROKER_HEAP; direct=$BROKER_DIRECT; main=org.apache.rocketmq.broker.BrokerStartup;;
    esac
    cd "$DATA_DIR"
    ulimit -n 65536 || { echo 'Cannot set nofile=65536; fix parent process limit' >&2; return 1; }
    # exec: the recorded child PID is the Java PID, without an intermediate shell.
    exec "$JAVA_HOME/bin/java" -server "-Xms$heap" "-Xmx$heap" \
        -XX:+UseG1GC -XX:+ExitOnOutOfMemoryError "-XX:MaxDirectMemorySize=$direct" \
        --add-opens=java.base/java.lang=ALL-UNNAMED \
        --add-opens=java.base/java.nio=ALL-UNNAMED \
        --add-opens=java.base/sun.nio.ch=ALL-UNNAMED \
        "-Xlog:gc*:file=$LOG_DIR/$c-gc.log:time,level,tags:filecount=5,filesize=20M" \
        "-Duser.home=$DATA_DIR" "-Drocketmq.home.dir=$MQ_HOME" \
        "-Drocketmq.logs.dir=$LOG_DIR" "-Drmq.component=$c" \
        "-Drmq.logback.configurationFile=$CONF/logback.xml" \
        -cp "$MQ_HOME/conf:$MQ_HOME/lib/*" "$main" -c "$CONF/$c.conf"
}
supervise() {
    # c remains available to the EXIT trap after this function returns.
    c=$1
    local child='' stopping=0 delay=5 began rc
    exec 8>"$RUN_DIR/$c.lock"
    flock -n 8 || exit 0
    record "$$" "$RUN_DIR/$c.guard.pid"
    trap 'stopping=1; if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || true; fi' TERM INT
    # If the guard itself fails unexpectedly, retain the live Java identity so
    # the next start refuses to create a second instance.
    trap 'rm -f "$RUN_DIR/$c.guard.pid"; if ! alive "$RUN_DIR/$c.java.pid"; then rm -f "$RUN_DIR/$c.java.pid"; fi' EXIT
    while (( ! stopping )); do
        # Keep each attempt's console output bounded in count. Application logs roll separately.
        for ((i=4; i>=1; i--)); do
            [[ ! -f $LOG_DIR/$c.console.$i.log ]] || mv -f "$LOG_DIR/$c.console.$i.log" "$LOG_DIR/$c.console.$((i+1)).log"
        done
        [[ ! -f $LOG_DIR/$c.console.log ]] || mv -f "$LOG_DIR/$c.console.log" "$LOG_DIR/$c.console.1.log"
        event "$c starting; retry delay=$delay seconds"
        began=$SECONDS
        (exec 8>&-; launch_java "$c") > "$LOG_DIR/$c.console.log" 2>&1 &
        child=$!
        record "$child" "$RUN_DIR/$c.java.pid"
        (( ! stopping )) || kill -TERM "$child" 2>/dev/null || true
        rc=0
        wait "$child" || rc=$?
        if (( stopping )); then
            # wait may be interrupted by TERM. Retain lock until Java really exits.
            while kill -0 "$child" 2>/dev/null; do wait "$child" 2>/dev/null || true; sleep 1; done
            break
        fi
        event "$c exited code=$rc; restart after $delay seconds"
        child=''
        rm -f "$RUN_DIR/$c.java.pid"
        (( SECONDS - began < 300 )) || delay=5
        sleep "$delay" & child=$!
        wait "$child" || true
        child=''
        delay=$((delay < 60 ? delay * 2 : 60))
        (( delay <= 60 )) || delay=60
    done
    event "$c guard stopped"
}
action=${1:-status}
if [[ $action == supervise ]]; then supervise "$2"; exit; fi
[[ $# -lt 2 ]] || {
    selected=$2; found=0
    for c in "${components[@]}"; do [[ $c != "$selected" ]] || found=1; done
    (( found )) || { echo "Invalid component: $selected" >&2; exit 2; }
    components=("$selected")
}
exec 9>"$RUN_DIR/operation.lock"
flock -w 10 9 || { echo 'Another operation is active' >&2; exit 1; }
case $action in
    start)
        [[ $NETWORK_ISOLATION_CONFIRMED == yes ]] || { echo 'Configure network isolation, then set NETWORK_ISOLATION_CONFIRMED=yes in runtime.env' >&2; exit 1; }
        for c in "${components[@]}"; do
            if alive "$RUN_DIR/$c.guard.pid"; then
                echo "$c guard already running; waiting for readiness"
            else
                if alive "$RUN_DIR/$c.java.pid"; then echo "$c orphan Java detected; inspect before starting" >&2; exit 1; fi
                # Do not append an unbounded nohup log. Guard events use syslog.
                nohup bash "$BASE/service.sh" supervise "$c" 9>&- > >(exec 9>&-; exec logger -t "rocketmq-$c-guard") 2>&1 < /dev/null &
            fi
            ready=0
            for ((i=0; i<START_TIMEOUT; i++)); do
                if alive "$RUN_DIR/$c.guard.pid" && alive "$RUN_DIR/$c.java.pid" && probe "$c"; then ready=1; break; fi
                sleep 1
            done
            (( ready )) || { echo "$c not ready; guard retained for retries. Inspect $LOG_DIR and run stop.sh if needed." >&2; exit 1; }
            echo "$c TCP ready (not a send/consume acceptance test)"
        done
        ;;
    stop)
        failed=0
        for ((j=${#components[@]}-1; j>=0; j--)); do
            c=${components[j]}
            # The guard handles TERM by disabling restarts and terminating its child.
            if alive "$RUN_DIR/$c.guard.pid"; then signal_record "$RUN_DIR/$c.guard.pid";
            else signal_record "$RUN_DIR/$c.java.pid"; fi
            for ((i=0; i<STOP_TIMEOUT; i++)); do
                if ! alive "$RUN_DIR/$c.guard.pid" && ! alive "$RUN_DIR/$c.java.pid"; then break; fi
                sleep 1
            done
            if alive "$RUN_DIR/$c.guard.pid" || alive "$RUN_DIR/$c.java.pid"; then
                echo "$c still stopping; no SIGKILL sent. Inspect process before retrying." >&2; failed=1
            else echo "$c stopped"; fi
        done
        exit "$failed"
        ;;
    status)
        failed=0
        for c in "${components[@]}"; do
            g=DOWN; p=DOWN; t=CLOSED
            alive "$RUN_DIR/$c.guard.pid" && g=UP || true
            alive "$RUN_DIR/$c.java.pid" && p=UP || true
            probe "$c" && t=OPEN || true
            printf '%-10s guard=%s java=%s tcp=%s\n' "$c" "$g" "$p" "$t"
            [[ $g == UP && $p == UP && $t == OPEN ]] || failed=1
        done
        echo 'TCP checks only; use mqadmin and application tests for cluster health.'
        exit "$failed"
        ;;
    *) echo 'Usage: start.sh|stop.sh|status.sh [namesrv|controller|broker]' >&2; exit 2;;
esac
