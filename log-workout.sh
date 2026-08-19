#!/bin/bash
# Logs a morning elliptical workout to Google Health API (Fitbit's
# successor platform). Intended to run daily via cron, but safe to run
# manually. Requires setup.sh to have been run once.
#
# Usage: log-workout.sh [--date YYYY-MM-DD] [--start HH:MM] [--duration MINUTES]
#
# Exit codes:
#   0  success
#   1  configuration / missing setup
#   2  network failure talking to Google
#   3  token refresh failed (re-run setup.sh)
#   4  activity log create failed

set -uo pipefail

CONFIG_DIR="${SPENKPUMP_CONFIG_DIR:-$HOME/.config/spenkpump}"
CONFIG_FILE="$CONFIG_DIR/config.json"
TOKENS_FILE="$CONFIG_DIR/tokens.json"
LOG_FILE="$CONFIG_DIR/log-workout.log"

TOKEN_URL="https://oauth2.googleapis.com/token"
API_BASE="https://health.googleapis.com/v4"
EXERCISE_TYPE="ELLIPTICAL"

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

for bin in curl jq date; do
  command -v "$bin" >/dev/null 2>&1 || fail 1 "'$bin' is required but not installed."
done

[[ -f "$CONFIG_FILE" ]] || fail 1 "Missing $CONFIG_FILE — run setup.sh first."
[[ -f "$TOKENS_FILE" ]] || fail 1 "Missing $TOKENS_FILE — run setup.sh first."

CLIENT_ID=$(jq -r '.client_id' "$CONFIG_FILE")
CLIENT_SECRET=$(jq -r '.client_secret' "$CONFIG_FILE")
REFRESH_TOKEN=$(jq -r '.refresh_token' "$TOKENS_FILE")

[[ -n "$CLIENT_ID" && "$CLIENT_ID" != "null" ]] || fail 1 "config.json missing client_id."
[[ -n "$REFRESH_TOKEN" && "$REFRESH_TOKEN" != "null" ]] || fail 1 "tokens.json missing refresh_token."

START_ISO=$(date -d "$LOG_DATE $START_TIME" -Iseconds 2>/dev/null) \
  || fail 1 "Could not parse date/time: '$LOG_DATE $START_TIME'"
END_ISO=$(date -d "$LOG_DATE $START_TIME $DURATION_MIN minutes" -Iseconds 2>/dev/null) \
  || fail 1 "Could not compute end time."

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
  local resp_file status resp
  resp_file="$(mktemp)"

  status=$(http_call "$resp_file" -X POST "$TOKEN_URL" \
    -d "client_id=$CLIENT_ID" \
    -d "client_secret=$CLIENT_SECRET" \
    -d "grant_type=refresh_token" \
    -d "refresh_token=$REFRESH_TOKEN") || { rm -f "$resp_file"; fail 2 "Network error refreshing access token."; }

  resp="$(cat "$resp_file")"
  rm -f "$resp_file"

  if [[ "$status" != "200" ]]; then
    fail 3 "Token refresh failed (HTTP $status): $resp"
  fi

  ACCESS_TOKEN=$(echo "$resp" | jq -r '.access_token')
  local new_refresh expires_in expires_at
  new_refresh=$(echo "$resp" | jq -r '.refresh_token // empty')
  expires_in=$(echo "$resp" | jq -r '.expires_in')

  if [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "null" ]]; then
    fail 3 "Token refresh response missing access_token: $resp"
  fi

  # Google usually does NOT rotate the refresh_token on refresh — keep the
  # existing one unless a new one was actually returned.
  [[ -n "$new_refresh" ]] && REFRESH_TOKEN="$new_refresh"

  expires_at=$(( $(date +%s) + expires_in ))

  umask 077
  jq -n --arg at "$ACCESS_TOKEN" --arg rt "$REFRESH_TOKEN" --argjson exp "$expires_at" \
    '{access_token: $at, refresh_token: $rt, expires_at: $exp}' >"$TOKENS_FILE.tmp" \
    && mv "$TOKENS_FILE.tmp" "$TOKENS_FILE"
  chmod 600 "$TOKENS_FILE"
}

# --- resolve Google Health user id ---
resolve_health_user_id() {
  local resp_file status resp
  resp_file="$(mktemp)"
  status=$(http_call "$resp_file" "$API_BASE/users/me/identity" \
    -H "Authorization: Bearer $ACCESS_TOKEN") || { rm -f "$resp_file"; fail 2 "Network error resolving health user id."; }

  resp="$(cat "$resp_file")"
  rm -f "$resp_file"

  if [[ "$status" != "200" ]]; then
    fail 3 "Identity lookup failed (HTTP $status): $resp"
  fi

  HEALTH_USER_ID=$(echo "$resp" | jq -r '.healthUserId // empty')
  [[ -n "$HEALTH_USER_ID" ]] || fail 3 "Identity response missing healthUserId: $resp"
}

# --- post the exercise data point ---
post_workout() {
  local resp_file status resp body
  body=$(jq -n --arg start "$START_ISO" --arg end "$END_ISO" --arg type "$EXERCISE_TYPE" '{
    exercise: {
      interval: { startTime: $start, endTime: $end },
      exerciseType: $type
    }
  }')

  resp_file="$(mktemp)"
  status=$(http_call "$resp_file" -X POST "$API_BASE/users/$HEALTH_USER_ID/dataTypes/exercise/dataPoints" \
    -H "Authorization: Bearer $ACCESS_TOKEN" \
    -H "Content-Type: application/json" \
    -d "$body") || { rm -f "$resp_file"; fail 2 "Network error posting exercise entry."; }

  resp="$(cat "$resp_file")"
  rm -f "$resp_file"

  if [[ "$status" != "200" && "$status" != "201" ]]; then
    fail 4 "Exercise log create failed (HTTP $status): $resp"
  fi

  log "INFO" "Logged elliptical workout: date=$LOG_DATE start=$START_TIME duration=${DURATION_MIN}min"
}

refresh_access_token
resolve_health_user_id
post_workout
