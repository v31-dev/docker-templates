#!/usr/bin/env bash
set -euo pipefail

# Check required environment variables
ENV_NOT_SET=false
check_env_var() {
  local var_name=$1
  if [ -z "${!var_name:-}" ]; then
    echo "Error: Environment Variable $var_name is not set. Exiting." >&2
    ENV_NOT_SET=true
  fi
}

REQUIRED_ENV_VARS=("LABELS" "ORG" "GITHUB_TOKEN" "NAME")
for var in "${REQUIRED_ENV_VARS[@]}"; do
  check_env_var "$var"
done

if [ "$ENV_NOT_SET" = true ]; then
  exit 1
fi

RUNNER_GROUP_ID="${RUNNER_GROUP_ID:-1}"
API_BASE="https://api.github.com/orgs/${ORG}/actions/runners"
LABELS_JSON="$(jq -cn --arg s "$LABELS" '$s | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))')"

if [ "$LABELS_JSON" = "[]" ]; then
  echo "Error: LABELS must contain at least one non-empty label. Exiting." >&2
  exit 1
fi

STOPPING=0
RUNNER_PID=""
RUNNER_ID=""
JOB_DIR=""

log() {
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
}

reap_runner() {
  local pid="$1"
  local first_sig="${2:-TERM}"
  local wait_ticks="${3:-20}"
  [[ -z "$pid" ]] && return 0
  if kill -0 -- -"$pid" 2>/dev/null; then
    kill -"$first_sig" -- -"$pid" 2>/dev/null || true
    for _ in $(seq 1 "$wait_ticks"); do
      kill -0 -- -"$pid" 2>/dev/null || break
      sleep 0.1
    done
  fi
  if kill -0 -- -"$pid" 2>/dev/null; then
    kill -TERM -- -"$pid" 2>/dev/null || true
    sleep 0.5
    kill -KILL -- -"$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null || true
}

delete_runner() {
  local id="$1"
  [[ -z "$id" ]] && return 0
  # Best-effort: 204 if idle/offline, 404 if GitHub already pruned it, 422 if a job was mid-flight.
  curl -fsS --connect-timeout 5 --max-time 10 -X DELETE \
    -H "Authorization: Bearer ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "${API_BASE}/${id}" >/dev/null 2>&1 || true
}

clean_state() {
  find /actions-runner/_work -mindepth 1 -delete 2>/dev/null || true
  find /actions-runner/_diag -mindepth 1 -delete 2>/dev/null || true
  [[ -n "$JOB_DIR" ]] && rm -rf "$JOB_DIR" 2>/dev/null || true
  JOB_DIR=""
  find /tmp /var/tmp /dev/shm -mindepth 1 -user "$(id -u)" -delete 2>/dev/null || true
}

on_signal() {
  STOPPING=1
  log "Shutdown requested; stopping runner..."
  reap_runner "$RUNNER_PID" INT 50
  delete_runner "$RUNNER_ID"
  clean_state
  exit 0
}

trap on_signal SIGTERM SIGINT

interruptible_sleep() {
  sleep "$1" &
  wait $! 2>/dev/null || true
}

# Clean up any leftovers from a prior abrupt exit (OOM / SIGKILL / host reboot)
clean_state

api_backoff=5
rapid_failures=0

while (( STOPPING == 0 )); do
  random_suffix="$(tr -d '-' </proc/sys/kernel/random/uuid | cut -c1-16)"
  runner_name="${NAME}-${random_suffix}"
  payload="$(jq -cn \
    --arg name "$runner_name" \
    --argjson group "$RUNNER_GROUP_ID" \
    --argjson labels "$LABELS_JSON" \
    '{name: $name, runner_group_id: $group, labels: $labels, work_folder: "_work"}')"

  resp_file="$(mktemp /tmp/jit-XXXXXX)"
  http_code="$(curl -sS --connect-timeout 15 --max-time 30 -o "$resp_file" -w '%{http_code}' -X POST \
    -H "Authorization: Bearer ${GITHUB_TOKEN}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    -d "$payload" \
    "${API_BASE}/generate-jitconfig" || true)"
  http_code="${http_code:-000}"
  resp_body="$(cat "$resp_file")"
  rm -f "$resp_file"

  if [ "$http_code" != "201" ]; then
    msg="$(jq -r '.message // empty' <<<"$resp_body" 2>/dev/null || true)"
    log "generate-jitconfig failed (HTTP ${http_code})${msg:+: $msg}"
    case "$http_code" in
      401|403|404|422)
        log "Fatal GitHub API error; exiting."
        exit 1
        ;;
    esac
    (( STOPPING )) && break
    interruptible_sleep "$api_backoff"
    api_backoff=$(( api_backoff < 60 ? api_backoff * 2 : 60 ))
    continue
  fi

  api_backoff=5
  RUNNER_ID="$(jq -r '.runner.id' <<<"$resp_body")"
  JIT_CONFIG="$(jq -r '.encoded_jit_config' <<<"$resp_body")"

  JOB_DIR="$(mktemp -d /tmp/job-XXXXXX)"
  mkdir -p "$JOB_DIR/home" "$JOB_DIR/tmp" "$JOB_DIR/cache/pip" "$JOB_DIR/cache/go-build" "$JOB_DIR/cache/npm" "$JOB_DIR/go"

  log "Starting ephemeral runner ${runner_name} (id=${RUNNER_ID})"
  started_at="$(date +%s)"

  # Run in its own session/process group with GITHUB_TOKEN removed from the job environment
  setsid env -u GITHUB_TOKEN \
    HOME="$JOB_DIR/home" \
    TMPDIR="$JOB_DIR/tmp" \
    XDG_CACHE_HOME="$JOB_DIR/cache" \
    PIP_CACHE_DIR="$JOB_DIR/cache/pip" \
    GOPATH="$JOB_DIR/go" \
    GOCACHE="$JOB_DIR/cache/go-build" \
    npm_config_cache="$JOB_DIR/cache/npm" \
    /actions-runner/run.sh --jitconfig "$JIT_CONFIG" &
  RUNNER_PID=$!

  rc=0
  wait "$RUNNER_PID" || rc=$?
  elapsed=$(( $(date +%s) - started_at ))

  # Reap any stray child processes from the job before wiping workspace and temp files
  reap_runner "$RUNNER_PID"
  RUNNER_PID=""
  (( STOPPING )) && break

  if (( rc != 0 )); then
    delete_runner "$RUNNER_ID"
  fi
  RUNNER_ID=""

  clean_state
  log "Runner ${runner_name} finished (exit=${rc}, duration=${elapsed}s); workspace wiped."

  if (( rc != 0 && elapsed < 15 )); then
    rapid_failures=$(( rapid_failures + 1 ))
    if (( rapid_failures >= 5 )); then
      log "Runner failed ${rapid_failures} times rapidly (check runner version or connectivity); exiting."
      exit 1
    fi
    interruptible_sleep $(( rapid_failures * 5 ))
  else
    rapid_failures=0
  fi
done

