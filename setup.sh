#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if (( EUID != 0 || $# != 2 )) || [[ $1 != --lab-vm ]]; then
    printf 'Usage: sudo bash setup.sh --lab-vm /path/to/agent-app-linux-x86\n' >&2
    exit 2
fi

repo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source_app=$(realpath -e -- "$2")
app_name=${source_app##*/}
case "$app_name:$(uname -m)" in
    agent_app.py:*|agent-app-linux-x86:x86_64|agent-app-linux-arm64:aarch64) ;;
    *) printf 'Unsupported app filename or architecture: %s\n' "$app_name" >&2; exit 2 ;;
esac
[[ -f $source_app ]] || { printf 'App is not a file: %s\n' "$source_app" >&2; exit 2; }

agent_home=/home/agent-admin/agent-app
log_dir=/var/log/agent-app
ssh_config=/etc/ssh/sshd_config.d/00-codyssey-agent.conf
status_rule=/etc/sudoers.d/agent-ufw-status

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    acl cron gzip iproute2 openssh-server procps psmisc python3 sudo ufw util-linux

if systemctl is-active --quiet firewalld.service; then
    printf 'Use a lab VM with UFW as its sole firewall manager.\n' >&2
    exit 1
fi
added_rules=$(/usr/sbin/ufw show added)
if grep -E '^ufw ' <<< "$added_rules" | grep -Ev '^ufw allow (20022|15034)/tcp$'; then
    printf 'Existing UFW rules conflict with this lab. Use a clean VM.\n' >&2
    exit 1
fi

for group in agent-common agent-core; do
    getent group "$group" >/dev/null || groupadd "$group"
done
for account in agent-admin agent-dev agent-test; do
    id "$account" >/dev/null 2>&1 || useradd --create-home --user-group --shell /bin/bash "$account"
    usermod -aG agent-common "$account"
done
usermod -aG agent-core agent-admin
usermod -aG agent-core agent-dev
if id -nG agent-test | tr ' ' '\n' | grep -Fxq agent-core; then
    printf 'agent-test already has agent-core access. Use a clean VM.\n' >&2
    exit 1
fi

setfacl -m g:agent-common:--x /home/agent-admin
install -d -o root -g agent-common -m 0750 "$agent_home"
install -d -o root -g agent-core -m 0750 "$agent_home/bin"
install -d -o agent-admin -g agent-common -m 2770 "$agent_home/upload_files"
install -d -o agent-admin -g agent-core -m 2770 "$agent_home/api_keys" "$log_dir"
install -d -o root -g agent-core -m 0750 /var/log/monitor /var/log/monitor/agent-app
install -d -o agent-admin -g agent-core -m 2770 /var/log/monitor/agent-app/archive
setfacl -m d:u::rwx,d:g::rwx,d:o::--- "$agent_home/upload_files" "$agent_home/api_keys" "$log_dir"

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
printf '%s\n' agent_api_key_test > "$scratch/t_secret.key"
install -o agent-admin -g agent-core -m 0660 "$scratch/t_secret.key" "$agent_home/api_keys/t_secret.key"
if [[ $app_name != *.py ]]; then
    runuser -u agent-admin -- ln -sfnT t_secret.key "$agent_home/api_keys/secret.key"
fi
install -o agent-dev -g agent-core -m 0750 "$repo/bin/monitor.sh" "$agent_home/bin/monitor.sh"
install -o root -g agent-core -m 0750 "$repo/bin/start-agent.sh" "$repo/bin/report.sh" "$repo/bin/archive.sh" "$agent_home/bin/"
install -o root -g agent-core -m 0750 "$source_app" "$agent_home/bin/$app_name"
for file in monitor.log .monitor.lock; do
    runuser -u agent-admin -- bash -c 'umask 0007; touch -- "$1"' bash "$log_dir/$file"
done

cat > "$scratch/agent-app.env" <<EOF
AGENT_HOME=$agent_home
AGENT_PORT=15034
AGENT_UPLOAD_DIR=$agent_home/upload_files
AGENT_KEY_PATH=$agent_home/api_keys/t_secret.key
AGENT_LOG_DIR=$log_dir
AGENT_APP_PATH=$agent_home/bin/$app_name
EOF
install -o root -g agent-core -m 0640 "$scratch/agent-app.env" /etc/agent-app.env

cat > "$scratch/agent-ufw-status" <<'EOF'
agent-admin ALL=(root) NOPASSWD: /usr/sbin/ufw status
EOF
visudo -cf "$scratch/agent-ufw-status"
install -o root -g root -m 0440 "$scratch/agent-ufw-status" "$status_rule"

cat > "$scratch/agent-app.service" <<EOF
[Unit]
Description=Codyssey Agent App
After=network.target

[Service]
Type=exec
User=agent-admin
Group=agent-admin
WorkingDirectory=$agent_home
ExecStart=$agent_home/bin/start-agent.sh
Restart=on-failure
RestartSec=3
UMask=0007
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
EOF
install -o root -g root -m 0644 "$scratch/agent-app.service" /etc/systemd/system/agent-app.service

if [[ -f $ssh_config ]]; then
    cp -p -- "$ssh_config" "$scratch/previous-ssh.conf"
fi
printf '%s\n' 'Port 20022' 'PermitRootLogin no' > "$scratch/ssh.conf"
install -o root -g root -m 0644 "$scratch/ssh.conf" "$ssh_config"
install -d -m 0755 /run/sshd
if ! /usr/sbin/sshd -t ||
   ! effective=$(/usr/sbin/sshd -T -C user=root,host=localhost,addr=127.0.0.1) ||
   [[ $(awk '$1 == "port" {print $2}' <<< "$effective") != 20022 ||
      $(awk '$1 == "permitrootlogin" {print $2}' <<< "$effective") != no ]]; then
    if [[ -f $scratch/previous-ssh.conf ]]; then
        cp -p -- "$scratch/previous-ssh.conf" "$ssh_config"
    else
        rm -- "$ssh_config"
    fi
    printf 'SSH configuration conflicts with port 20022 or PermitRootLogin no.\n' >&2
    exit 1
fi

/usr/sbin/ufw default deny incoming
/usr/sbin/ufw default allow outgoing
/usr/sbin/ufw default deny routed
/usr/sbin/ufw allow 20022/tcp
/usr/sbin/ufw allow 15034/tcp
/usr/sbin/ufw --force enable
if systemctl is-active --quiet ssh.socket || systemctl is-enabled --quiet ssh.socket; then
    systemctl disable --now ssh.socket
fi
systemctl enable ssh.service
systemctl restart ssh.service

if ! crontab -u agent-admin -l > "$scratch/current-cron" 2> "$scratch/cron-error"; then
    if ! grep -Fxq 'no crontab for agent-admin' "$scratch/cron-error"; then
        cat "$scratch/cron-error" >&2
        exit 1
    fi
fi
sed '/# codyssey-agent-monitor$/d' "$scratch/current-cron" > "$scratch/new-cron"
printf '%s\n' "* * * * * /bin/bash -o pipefail -c '$agent_home/bin/monitor.sh 2>&1 | /usr/bin/logger -t agent-monitor' # codyssey-agent-monitor" >> "$scratch/new-cron"
crontab -u agent-admin "$scratch/new-cron"
systemctl daemon-reload
systemctl enable cron.service agent-app.service
systemctl start cron.service
systemctl restart agent-app.service
for attempt in {1..30}; do
    if [[ -n $(ss -H -ltn 'sport = :15034') ]]; then
        runuser -u agent-admin -- "$agent_home/bin/monitor.sh"
        printf '\n%s\n' 'Check boot output with: sudo journalctl -u agent-app.service -b --no-pager -o cat'
        exit 0
    fi
    sleep 1
done
journalctl -u agent-app.service -n 30 --no-pager -o cat >&2
printf 'Agent app did not start listening on TCP 15034.\n' >&2
exit 1
