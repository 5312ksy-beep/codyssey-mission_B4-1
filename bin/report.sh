#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
source /etc/agent-app.env

if (( $# != 0 && $# != 2 )); then
    printf 'Usage: %s ["YYYY-MM-DD HH:MM:SS" "YYYY-MM-DD HH:MM:SS"]\n' "$0" >&2
    exit 2
fi
if (( $# == 2 )); then
    for bound in "$@"; do
        if [[ $(date -d "$bound" '+%F %T' 2>/dev/null) != "$bound" ]]; then
            printf 'Invalid timestamp: %s\n' "$bound" >&2
            exit 2
        fi
    done
    if [[ $1 > $2 ]]; then
        printf 'Start must be at or before end.\n' >&2
        exit 2
    fi
fi

log_file=$AGENT_LOG_DIR/monitor.log
exec 9< "$AGENT_LOG_DIR/.monitor.lock"
flock -s 9
logs=()
for ((index = 9; index > 0; index--)); do
    if [[ -f $log_file.$index ]]; then
        logs+=("$log_file.$index")
    fi
done
if [[ -f $log_file ]]; then
    logs+=("$log_file")
fi
awk -v start="${1:-}" -v end="${2:-}" '
    function record(metric, value) {
        value += 0
        totals[metric] += value
        if (count == 1 || value > maximum[metric]) {
            maximum[metric] = value
            max_time[metric] = stamp
        }
        if (count == 1 || value < minimum[metric]) {
            minimum[metric] = value
            min_time[metric] = stamp
        }
    }
    NF == 6 && $3 ~ /^PID:[0-9]+$/ &&
        $4 ~ /^CPU:[0-9]+([.][0-9]+)?%$/ &&
        $5 ~ /^MEM:[0-9]+([.][0-9]+)?%$/ &&
        $6 ~ /^DISK_USED:[0-9]+%$/ {
        stamp = substr($1, 2) " " substr($2, 1, length($2) - 1)
        if ((start != "" && stamp < start) || (end != "" && stamp > end)) next
        ++count
        record("CPU", substr($4, 5))
        record("MEM", substr($5, 5))
        record("DISK_USED", substr($6, 11))
    }
    END {
        print "====== STATISTICS REPORT ======"
        split("CPU MEM DISK_USED", metrics, " ")
        for (i = 1; i <= 3 && count; i++) {
            metric = metrics[i]
            printf "[%s]\nAverage : %.1f%%\nMaximum : %.1f%% at %s\nMinimum : %.1f%% at %s\n",
                metric, totals[metric] / count, maximum[metric], max_time[metric], minimum[metric], min_time[metric]
        }
        printf "[Samples]\nData Points: %d samples\n", count
    }
' "${logs[@]}" </dev/null
