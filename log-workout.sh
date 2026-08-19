#!/bin/bash
# Logs a morning elliptical workout to Fitbit. Intended to run daily via
# cron, but safe to run manually. Requires setup.sh to have been run once.
#
# Usage: log-workout.sh [--date YYYY-MM-DD] [--start HH:MM] [--duration MINUTES]
#
# Exit codes:
#   0  success
#   1  configuration / missing setup
#   2  network failure talking to Fitbit
#   3  token refresh failed (re-run setup.sh)
#   4  activity lookup failed
#   5  activity log POST failed

set -uo pipefail

CONFIG_DIR="${FITBIT_LOGGER_CONFIG_DIR:-$HOME/.config/fitbit-logger}"
CONFIG_FILE="$CONFIG_DIR/config.json"
TOKENS_FILE="$CONFIG_DIR/tokens.json"
ACTIVITY_ID_CACHE="$CONFIG_DIR/activity-id.cache"
LOG_FILE="$CONFIG_DIR/log-workout.log"

TOKEN_URL="https://api.fitbit.com/oauth2/token"
API_BASE="https://api.fitbit.com/1"

DEFAULT_START="06:30"
DEFAULT_DURATION_MIN=30

START_TIME="$DEFAULT_START"
DURATION_MIN="$DEFAULT_DURATION_MIN"
LOG_DATE="$(date +%Y-%m-%d)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --date) LOG_DATE="$2"; shift 2 ;;
    --start) START_TIME="$2"; shift 2 ;;
    --duration) DURATION_MIN="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

DURATION_MILLIS=$(( DURATION_MIN * 60 * 1000 ))

mkdir -p "$CONFIG_DIR"
touch "$LOG_FILE"

log() {
  local level="$1"; shift
  echo "$(date -Iseconds) [$level] $*" | tee -a "$LOG_FILE" >&2
}

fail() {
  local code="$1"; shift
  log "ERROR" "$*"
  exit "$code"
}

for bin in curl jq; do
  command -v "$bin" >/dev/null 2>&1 || fail 1 "'$bin' is required but not installed."
done

[[ -f "$CONFIG_FILE" ]] || fail 1 "Missing $CONFIG_FILE — run setup.sh first."
[[ -f "$TOKENS_FILE" ]] || fail 1 "Missing $TOKENS_FILE — run setup.sh first."

CLIENT_ID=$(jq -r '.client_id' "$CONFIG_FILE")
CLIENT_SECRET=$(jq -r '.client_secret' "$CONFIG_FILE")
REFRESH_TOKEN=$(jq -r '.refresh_token' "$TOKENS_FILE")

[[ -n "$CLIENT_ID" && "$CLIENT_ID" != "null" ]] || fail 1 "config.json missing client_id."
[[ -n "$REFRESH_TOKEN" && "$REFRESH_TOKEN" != "null" ]] || fail 1 "tokens.json missing refresh_token."

# --- curl wrapper: distinguishes network failure from HTTP error ---
# Writes response body to $1, prints HTTP status code to stdout.
http_call() {
  local out_file="$1"; shift
  local status
  if ! status=$(curl -s -o "$out_file" -w '%{http_code}' --max-time 20 "$@"); then
    return 2
  fi
  echo "$status"
}

# --- refresh access token ---
refresh_access_token() {
  local basic_auth resp_file status resp
  basic_auth="$(printf '%s:%s' "$CLIENT_ID" "$CLIENT_SECRET" | base64 -w0)"
  resp_file="$(mktemp)"

  status=$(http_call "$resp_file" -X POST "$TOKEN_URL" \
    -H "Authorization: Basic $basic_auth" \
    -H "Content-Type: application/x-www-form-urlencoded" \
    -d "grant_type=refresh_token" \
    -d "refresh_token=$REFRESH_TOKEN") || { rm -f "$resp_file"; fail 2 "Network error refreshing access token."; }

  resp="$(cat "$resp_file")"
  rm -f "$resp_file"

  if [[ "$status" != "200" ]]; then
    fail 3 "Token refresh failed (HTTP $status): $resp"
  fi

  ACCESS_TOKEN=$(echo "$resp" | jq -r '.access_token')
  local new_refresh expires_in expires_at
  new_refresh=$(echo "$resp" | jq -r '.refresh_token')
  expires_in=$(echo "$resp" | jq -r '.expires_in')

  if [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "null" ]]; then
    fail 3 "Token refresh response missing access_token: $resp"
  fi

  expires_at=$(( $(date +%s) + expires_in ))

  # Persist rotated refresh_token immediately — Fitbit invalidates the old
  # one, so losing this write breaks the next run.
  umask 077
  jq -n --arg at "$ACCESS_TOKEN" --arg rt "$new_refresh" --argjson exp "$expires_at" \
    '{access_token: $at, refresh_token: $rt, expires_at: $exp}' >"$TOKENS_FILE.tmp" \
    && mv "$TOKENS_FILE.tmp" "$TOKENS_FILE"
  chmod 600 "$TOKENS_FILE"
}

# --- resolve elliptical activityId (cached after first lookup) ---
resolve_activity_id() {
  if [[ -s "$ACTIVITY_ID_CACHE" ]]; then
    ACTIVITY_ID="$(cat "$ACTIVITY_ID_CACHE")"
    return
  fi

  local resp_file status resp
  resp_file="$(mktemp)"
  status=$(http_call "$resp_file" -G "$API_BASE/activities/search.json" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    --data-urlencode "query=elliptical") || { rm -f "$resp_file"; fail 2 "Network error looking up activityId."; }

  resp="$(cat "$resp_file")"
  rm -f "$resp_file"

  if [[ "$status" != "200" ]]; then
    fail 4 "Activity search failed (HTTP $status): $resp"
  fi

  ACTIVITY_ID=$(echo "$resp" | jq -r '.results[0].activityId // empty')
  if [[ -z "$ACTIVITY_ID" ]]; then
    fail 4 "Could not resolve an activityId for 'elliptical'. Response: $resp"
  fi

  echo "$ACTIVITY_ID" >"$ACTIVITY_ID_CACHE"
}

# --- post the activity log entry ---
post_workout() {
  local resp_file status resp
  resp_file="$(mktemp)"
  status=$(http_call "$resp_file" -X POST "$API_BASE/user/-/activities.json" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    --data-urlencode "activityId=$ACTIVITY_ID" \
    --data-urlencode "startTime=$START_TIME" \
    --data-urlencode "durationMillis=$DURATION_MILLIS" \
    --data-urlencode "date=$LOG_DATE") || { rm -f "$resp_file"; fail 2 "Network error posting activity log."; }

  resp="$(cat "$resp_file")"
  rm -f "$resp_file"

  if [[ "$status" != "201" && "$status" != "200" ]]; then
    fail 5 "Activity log POST failed (HTTP $status): $resp"
  fi

  log "INFO" "Logged elliptical workout: date=$LOG_DATE start=$START_TIME duration=${DURATION_MIN}min activityId=$ACTIVITY_ID"
}

refresh_access_token
resolve_activity_id
post_workout
