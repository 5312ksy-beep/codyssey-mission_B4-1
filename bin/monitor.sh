#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
umask 0007

source /etc/agent-app.env

fail() {
    printf '[ERROR] %s\n' "$*" >&2
    exit 1
}

cpu_ticks() {
    awk '/^cpu / {
        idle = $5 + $6
        total = $2 + $3 + $4 + idle + $7 + $8 + $9
        printf "%.0f %.0f\n", total, idle
        exit
    }' /proc/stat
}

warn_above() {
    local label=$1 usage=$2 threshold=$3
    if awk -v usage="$usage" -v threshold="$threshold" 'BEGIN { exit !(usage > threshold) }'; then
        printf '[WARNING] %s threshold exceeded (%s%% > %s%%)\n' "$label" "$usage" "$threshold"
    fi
}

printf '%s\n' '====== SYSTEM MONITOR RESULT ======' '[HEALTH CHECK]'
candidate_pids=$(pgrep -u agent-admin -f -- 'agent[-_]app' || true)
app_pids=()
for candidate in $candidate_pids; do
    argv=()
    mapfile -d '' -t argv 2>/dev/null < "/proc/$candidate/cmdline" || continue
    if [[ ${argv[0]:-} == "$AGENT_APP_PATH" ||
          ( ${argv[0]:-} == /usr/bin/python3 && ${argv[1]:-} == "$AGENT_APP_PATH" ) ]]; then
        app_pids+=("$candidate")
    fi
done

(( ${#app_pids[@]} )) || fail "Process ${AGENT_APP_PATH##*/} is not running"
printf 'Checking process %s... [OK] (PID candidates: %s)\n' "${AGENT_APP_PATH##*/}" "${app_pids[*]}"

listeners=$(ss -H -ltnp "sport = :$AGENT_PORT") || fail 'Unable to read listening TCP sockets'
pid=''
for candidate in "${app_pids[@]}"; do
    if [[ $listeners == *"pid=$candidate,"* ]]; then
        pid=$candidate
        break
    fi
done
[[ -n $pid ]] || fail "No TCP $AGENT_PORT listener owned by the app (run the monitor as agent-admin)"
printf 'Checking TCP port %s... [OK] (PID: %s)\n' "$AGENT_PORT" "$pid"

if ufw_state=$(sudo -n /usr/sbin/ufw status 2>&1); then
    if grep -Fxq 'Status: active' <<< "$ufw_state"; then
        printf 'Checking UFW... [OK] (active)\n'
    else
        printf '[WARNING] UFW is inactive\n'
    fi
else
    printf '[WARNING] Unable to read UFW status (%s)\n' "$ufw_state"
fi

read -r first_total first_idle < <(cpu_ticks) || fail 'Unable to read CPU counters'
sleep 1
read -r last_total last_idle < <(cpu_ticks) || fail 'Unable to read CPU counters'
cpu=$(awk -v total="$((last_total - first_total))" -v idle="$((last_idle - first_idle))" '
    BEGIN { if (total <= 0 || idle < 0 || idle > total) exit 1; printf "%.1f", 100 * (total - idle) / total }
') || fail 'Invalid CPU counters'
mem=$(awk '
    $1 == "MemTotal:" { total = $2 }
    $1 == "MemAvailable:" { available = $2; found = 1 }
    END {
        if (!total || !found || available > total) exit 1
        printf "%.1f", 100 * (total - available) / total
    }
' /proc/meminfo) || fail 'Unable to read memory usage'
disk=$(df -P / | awk 'NR == 2 && $5 ~ /^[0-9]+%$/ { sub(/%$/, "", $5); print $5 }')
[[ -n $disk ]] || fail 'Unable to read root filesystem usage'

printf '\n%s\nCPU Usage : %s%%\nMEM Usage : %s%%\nDISK Used : %s%%\n' '[RESOURCE MONITORING]' "$cpu" "$mem" "$disk"
warn_above CPU "$cpu" 20
warn_above MEM "$mem" 10
warn_above DISK_USED "$disk" 80

log_file=$AGENT_LOG_DIR/monitor.log
max_bytes=10000000
archive_count=9
exec 9>> "$AGENT_LOG_DIR/.monitor.lock"
flock -x 9
printf -v line '[%s] PID:%s CPU:%s%% MEM:%s%% DISK_USED:%s%%' "$(date '+%F %T')" "$pid" "$cpu" "$mem" "$disk"

if [[ -f $log_file ]]; then
    size=$(stat -c '%s' -- "$log_file")
    if (( size + ${#line} + 1 > max_bytes )); then
        for ((index = archive_count; index > 1; index--)); do
            previous=$log_file.$((index - 1))
            if [[ -f $previous ]]; then
                mv -fT -- "$previous" "$log_file.$index"
            fi
        done
        mv -fT -- "$log_file" "$log_file.1"
        printf '[INFO] Rotated: %s\n' "$log_file"
    fi
fi
printf '%s\n' "$line" >> "$log_file"
printf '[INFO] Log appended: %s\n' "$log_file"
