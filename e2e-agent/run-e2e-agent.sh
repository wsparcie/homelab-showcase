#!/bin/sh
# Weekly exploratory run of the e2e agent (a browser agent driven by an LLM through the gateway) on the agent VM.
# Runs as root from a systemd service. The source of the agent is copied to
# /var/lib/e2e-agent/src from the workstation: the VM holds no Git credential.
#
# Two phases, each in a throwaway container (no capabilities, read-only root filesystem, memory and CPU limits):
#   1. install: `npm ci` on the "e2e-agent" network (public internet, so the npm registry works). No secrets inside.
#   2. agent, once per app, on the "e2e-agent-run" network: DNS, the LiteLLM gateway and Cloudflare's ranges only.
#      It holds the budget-capped LiteLLM key "e2e" and, for apps that have one, that app's test account. The browser
#      is signed in by code before the model starts, so the model never sees the password.
# Test accounts come from /etc/e2e-agent/agent.env as E2E_AGENT_<APP>_EMAIL / E2E_AGENT_<APP>_PASSWORD.
set -eu

: "${E2E_LLM_KEY:?E2E_LLM_KEY is not set (see /etc/e2e-agent/agent.env)}"
E2E_LLM_BASE_URL="${E2E_LLM_BASE_URL:-http://192.0.2.71:4000/v1}"
E2E_LLM_MODEL="${E2E_LLM_MODEL:-deepseek-flash}"
E2E_AGENT_STEPS="${E2E_AGENT_STEPS:-25}"
APPS="${E2E_AGENT_APPS:-app-one app-two app-three}"

STATE=/var/lib/e2e-agent
SRC="$STATE/src"
WORK="$STATE/work"
OUT="$STATE/reports/$(date +%F)"
IMAGE=mcr.microsoft.com/playwright:v1.65.1-noble@sha256:1507cbfc550a63a6b7396791ca4f00df17beb56342d2447b3f106c306f525579

# The VM has 4 GiB and also runs other agents: do not start unless there is room for the browser.
if ! awk '/^MemAvailable:/ { exit ($2 < 1800000) }' /proc/meminfo; then
  echo "skipping: less than 1.8 GiB available"
  exit 0
fi

if [ ! -f "$SRC/agent/explore.ts" ] || [ ! -f "$SRC/package-lock.json" ]; then
  echo "no agent source in $SRC: copy it from the workstation first (see docs/e2e-agent.md)"
  exit 1
fi

mkdir -p "$STATE" "$OUT"
chmod 0750 "$STATE"
chmod 0777 "$OUT"
rm -rf "$WORK"
mkdir -p "$WORK"
chmod 0777 "$WORK"

HARDEN="--user pwuser --cap-drop ALL --security-opt no-new-privileges --read-only --tmpfs /tmp:size=256m \
  --memory 1500m --memory-swap 1500m --cpus 2 --pids-limit 512 --shm-size 512m -e HOME=/tmp -e npm_config_cache=/tmp/npm"

echo "== install"
# shellcheck disable=SC2086
timeout 600 docker run --rm --name e2e-agent-install --network e2e-agent --dns 192.0.2.2 $HARDEN \
  -v "$SRC:/src:ro" -v "$WORK:/work" "$IMAGE" sh -c '
    set -e
    cp -r /src/. /work/
    cd /work
    npm ci --no-audit --no-fund --ignore-scripts
  '

login_path() {
  echo /login
}

failed=0
results=""
for app in $APPS; do
  up=$(echo "$app" | tr 'a-z' 'A-Z')
  email=$(printenv "E2E_AGENT_${up}_EMAIL" || true)
  password=$(printenv "E2E_AGENT_${up}_PASSWORD" || true)
  envfile=$(mktemp)
  chmod 0600 "$envfile"
  {
    echo "E2E_LLM_KEY=$E2E_LLM_KEY"
    echo "E2E_LLM_BASE_URL=$E2E_LLM_BASE_URL"
    echo "E2E_LLM_MODEL=$E2E_LLM_MODEL"
    echo "E2E_AGENT_URL=https://$app.apps.example.com"
    echo "E2E_AGENT_STEPS=$E2E_AGENT_STEPS"
    echo "E2E_AGENT_LOGIN_PATH=$(login_path "$app")"
    echo "E2E_REPORT_DIR=/out"
    if [ -n "$email" ] && [ -n "$password" ]; then
      echo "E2E_AGENT_EMAIL=$email"
      echo "E2E_AGENT_PASSWORD=$password"
    fi
  } > "$envfile"

  echo "== $app ($([ -n "$email" ] && echo signed in || echo public))"
  # shellcheck disable=SC2086
  if timeout 900 docker run --rm --name "e2e-agent-$app" --network e2e-agent-run --dns 192.0.2.2 $HARDEN \
      --env-file "$envfile" -v "$WORK:/work:ro" -v "$OUT:/out" -w /work "$IMAGE" sh -c '
        E2E_CHROME_PATH="$(find /ms-playwright -type f -name chrome-headless-shell | head -1)"
        [ -n "$E2E_CHROME_PATH" ] || E2E_CHROME_PATH="$(find /ms-playwright -type f -name chrome | head -1)"
        export E2E_CHROME_PATH
        npx tsx agent/explore.ts
      '; then
    results="$results{\"app\":\"$app\",\"ok\":true},"
  else
    failed=1
    results="$results{\"app\":\"$app\",\"ok\":false},"
  fi
  rm -f "$envfile"
done

rm -rf "$WORK"
printf '{"time":"%s","reports":"%s","results":[%s]}\n' "$(date -Is)" "$OUT" "${results%,}" > "$STATE/last-run.json"
find "$STATE/reports" -mindepth 1 -maxdepth 1 -type d -mtime +90 -exec rm -rf {} +
exit "$failed"
