#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
umask 0007
source /etc/agent-app.env

archive_dir=/var/log/monitor/agent-app/archive
if [[ ! -d $AGENT_LOG_DIR || ! -r $AGENT_LOG_DIR || ! -w $AGENT_LOG_DIR ||
      ! -d $archive_dir || ! -r $archive_dir || ! -w $archive_dir ]]; then
    printf '[WARNING] Log or archive directory is missing or inaccessible.\n' >&2
    exit 1
fi
cd -- "$AGENT_LOG_DIR"

state=$(systemctl show -p ActiveState --value agent-app.service)
if [[ $state != inactive && $state != failed ]]; then
    printf '[WARNING] Stop agent-app.service for archive maintenance (current state: %s).\n' "$state" >&2
    exit 1
fi

exec 9>> "$AGENT_LOG_DIR/.monitor.lock"
flock -x 9
cutoff=$(date -d '7 days ago' +%s)
shopt -s nullglob
count=0
temporary=''
trap 'if [[ -n $temporary ]]; then rm -f -- "$temporary"; fi' EXIT
for log in "$AGENT_LOG_DIR"/*.log; do
    [[ -f $log && ! -L $log ]] || continue
    [[ $(stat -c '%Y' -- "$log") -le $cutoff ]] || continue
    if fuser -s "$log"; then
        printf '[WARNING] Skipping an open log: %s\n' "$log" >&2
        continue
    fi
    timestamp=$(date '+%Y%m%dT%H%M%S%N')
    destination=$archive_dir/${log##*/}.$timestamp.gz
    temporary=$(mktemp -- "$archive_dir/.archive.XXXXXXXX")
    gzip -c -- "$log" > "$temporary"
    gzip -t -- "$temporary"
    chmod 0660 "$temporary"
    ln -T -- "$temporary" "$destination"
    rm -- "$log" "$temporary"
    temporary=''
    count=$((count + 1))
    printf '[INFO] Archived: %s\n' "$destination"
done
printf '[INFO] Logs archived: %s\n' "$count"
find "$archive_dir" -maxdepth 1 -type f -name '*.gz' -mmin +43199 -print -delete
