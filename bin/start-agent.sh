#!/usr/bin/env bash
set -euo pipefail

set -a
source /etc/agent-app.env
set +a
umask 0007
cd "$AGENT_HOME"

if [[ $AGENT_APP_PATH == *.py ]]; then
    exec /usr/bin/python3 -u "$AGENT_APP_PATH"
fi

# The supplied Linux binary expects the directory and opens secret.key itself.
export AGENT_KEY_PATH=${AGENT_KEY_PATH%/*}
exec "$AGENT_APP_PATH"
