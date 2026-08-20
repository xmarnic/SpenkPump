#!/bin/bash
# Logs an elliptical workout to Google Health API (Fitbit's successor
# platform). Defaults to right now (current date/time). Intended to run
# daily via cron immediately after a workout, but safe to run manually.
# Requires setup.sh to have been run once.
#
# Usage: log-workout.sh [--date YYYY-MM-DD] [--start HH:MM] [--duration MINUTES]
#                        [--distance-miles N] [--avg-hr N] [--weight-lbs N]
#
# Exit codes:
#   0  success
#   1  configuration / missing setup
#   2  network failure talking to Google
#   3  token refresh failed (re-run setup.sh)
#   4  activity log create failed

set -uo pipefail

DATA_DIR="${SPENKPUMP_DATA_DIR:-$HOME/.local/share/spenkpump}"
STATE_DIR="${SPENKPUMP_STATE_DIR:-$HOME/.local/state/spenkpump}"
CONFIG_FILE="$DATA_DIR/config.json"
TOKENS_FILE="$DATA_DIR/tokens.json"
LOG_FILE="$STATE_DIR/spenkpump.log"

TOKEN_URL="https://oauth2.googleapis.com/token"
API_BASE="https://health.googleapis.com/v4"
EXERCISE_TYPE="ELLIPTICAL"
ELLIPTICAL_MET=5.0  # Compendium of Physical Activities: "elliptical trainer, moderate effort"

DEFAULT_DURATION_MIN=50
DEFAULT_DISTANCE_MILES=4.68
DEFAULT_AVG_HR=128
DEFAULT_WEIGHT_LBS=215

START_TIME="$(date +%H:%M)"
DURATION_MIN="$DEFAULT_DURATION_MIN"
DISTANCE_MILES="$DEFAULT_DISTANCE_MILES"
AVG_HR="$DEFAULT_AVG_HR"
WEIGHT_LBS="$DEFAULT_WEIGHT_LBS"
LOG_DATE="$(date +%Y-%m-%d)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --date) LOG_DATE="$2"; shift 2 ;;
    --start) START_TIME="$2"; shift 2 ;;
    --duration) DURATION_MIN="$2"; shift 2 ;;
    --distance-miles) DISTANCE_MILES="$2"; shift 2 ;;
    --avg-hr) AVG_HR="$2"; shift 2 ;;
    --weight-lbs) WEIGHT_LBS="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

mkdir -p "$STATE_DIR"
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

# Google Health requires startUtcOffset/endUtcOffset alongside startTime/endTime
# on the exercise interval — Fitbit's display uses this per-datapoint offset to
# render local time, not the account timezone setting or the tz baked into the
# RFC3339 offset on startTime/endTime. Omitting it defaults to 0s (UTC) and
# workouts show up shifted by the local UTC offset.
offset_to_seconds() {
  local off="$1" sign=1
  [[ "$off" == -* ]] && sign=-1
  off="${off#[-+]}"
  echo $(( sign * (10#${off:0:2} * 3600 + 10#${off:2:2} * 60) ))
}
START_UTC_OFFSET="$(offset_to_seconds "$(date -d "$LOG_DATE $START_TIME" +%z)")s"
END_UTC_OFFSET="$(offset_to_seconds "$(date -d "$LOG_DATE $START_TIME $DURATION_MIN minutes" +%z)")s"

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
  body=$(jq -n \
    --arg start "$START_ISO" --arg end "$END_ISO" \
    --arg startOffset "$START_UTC_OFFSET" --arg endOffset "$END_UTC_OFFSET" \
    --arg type "$EXERCISE_TYPE" \
    --argjson miles "$DISTANCE_MILES" --argjson durationMin "$DURATION_MIN" --argjson avgHr "$AVG_HR" \
    --argjson weightLbs "$WEIGHT_LBS" --argjson met "$ELLIPTICAL_MET" '
    ($miles * 1609.344 * 1000) as $distanceMm |
    ($durationMin * 60) as $durationS |
    ($weightLbs * 0.45359237) as $weightKg |
    ($met * $weightKg * ($durationMin / 60)) as $calories |
    {
      exercise: {
        interval: {
          startTime: $start, endTime: $end,
          startUtcOffset: $startOffset, endUtcOffset: $endOffset
        },
        exerciseType: $type,
        metricsSummary: {
          distanceMillimeters: $distanceMm,
          averageSpeedMillimetersPerSecond: ($distanceMm / $durationS),
          averagePaceSecondsPerMeter: ($durationS / ($distanceMm / 1000)),
          averageHeartRateBeatsPerMinute: ($avgHr | tostring),
          caloriesKcal: $calories
        }
      }
    }
  ')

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
