#!/bin/bash
# One-time setup: authorize this script against your Google Health API
# account (Fitbit's successor platform). Run this once, then use
# log-workout.sh going forward.
#
# Prerequisite: a Google Cloud OAuth 2.0 Client ID of type "Web Server"
# with authorized redirect URI https://www.google.com — see README.md for
# the registration steps at https://developers.google.com/health/setup

set -euo pipefail

CONFIG_DIR="${SPENKPUMP_CONFIG_DIR:-$HOME/.config/spenkpump}"
CONFIG_FILE="$CONFIG_DIR/config.json"
TOKENS_FILE="$CONFIG_DIR/tokens.json"

AUTHORIZE_URL="https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL="https://oauth2.googleapis.com/token"
REDIRECT_URI="https://www.google.com"
SCOPES="https://www.googleapis.com/auth/googlehealth.activity_and_fitness.readonly https://www.googleapis.com/auth/googlehealth.activity_and_fitness.writeonly"

for bin in curl jq; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "ERROR: '$bin' is required but not installed." >&2
    exit 1
  fi
done

mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"

cat <<'EOF'
=== Google Health API Setup ===

1. Go to https://developers.google.com/health/setup and click "Enable the
   API and get an OAuth 2.0 Client ID".
2. Create (or pick) a Google Cloud project.
3. When asked "Where are you calling from?", choose: Web Server
4. Authorized redirect URI: https://www.google.com
5. Configure the OAuth consent screen as "External" / Testing, and add
   your own Google account as a test user (no Google review needed for
   personal use).
6. Copy the Client ID and Client Secret shown (or from the downloaded
   credentials.json — the value is under .web.client_id / .web.client_secret).

EOF

read -rp "Client ID: " CLIENT_ID
read -rsp "Client Secret: " CLIENT_SECRET
echo

if [[ -z "$CLIENT_ID" || -z "$CLIENT_SECRET" ]]; then
  echo "ERROR: Client ID and Client Secret cannot be empty." >&2
  exit 1
fi

umask 077
cat >"$CONFIG_FILE" <<EOF
{
  "client_id": "$CLIENT_ID",
  "client_secret": "$CLIENT_SECRET"
}
EOF
chmod 600 "$CONFIG_FILE"
echo "Saved app credentials to $CONFIG_FILE"

# REDIRECT_URI and SCOPES are fixed literals, percent-encoded by hand here
# rather than pulling in a URL-encoding dependency.
REDIRECT_URI_ENCODED="https%3A%2F%2Fwww.google.com"
SCOPES_ENCODED="https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fgooglehealth.activity_and_fitness.readonly%20https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fgooglehealth.activity_and_fitness.writeonly"

AUTH_URL="${AUTHORIZE_URL}?client_id=${CLIENT_ID}&redirect_uri=${REDIRECT_URI_ENCODED}&response_type=code&access_type=offline&prompt=consent&scope=${SCOPES_ENCODED}"

cat <<EOF

=== Authorize this app ===

Open this URL in your browser, log in, and click "Allow" (you'll likely
see an "unverified app" warning first — click Advanced, then "Go to
[app name] (unsafe)"; this is expected for a personal Testing-mode app):

${AUTH_URL}

You'll be redirected to https://www.google.com/?code=XXXX&scope=...
Copy the value after "code=" (up to the next "&"), or just paste the
whole redirected URL below and it'll be extracted.

EOF

read -rp "Paste the code or full redirect URL: " RAW_INPUT

if [[ "$RAW_INPUT" == *"code="* ]]; then
  AUTH_CODE="${RAW_INPUT#*code=}"
  AUTH_CODE="${AUTH_CODE%%&*}"
  AUTH_CODE="${AUTH_CODE%%#*}"
else
  AUTH_CODE="$RAW_INPUT"
fi

if [[ -z "$AUTH_CODE" ]]; then
  echo "ERROR: could not extract an authorization code from input." >&2
  exit 1
fi

RESP_FILE="$(mktemp)"
HTTP_STATUS=$(curl -s -o "$RESP_FILE" -w '%{http_code}' -X POST "$TOKEN_URL" \
  -d "client_id=$CLIENT_ID" \
  -d "client_secret=$CLIENT_SECRET" \
  -d "code=$AUTH_CODE" \
  -d "grant_type=authorization_code" \
  -d "redirect_uri=$REDIRECT_URI")

RESPONSE="$(cat "$RESP_FILE")"
rm -f "$RESP_FILE"

if [[ "$HTTP_STATUS" != "200" ]]; then
  echo "ERROR: token exchange failed (HTTP $HTTP_STATUS):" >&2
  echo "$RESPONSE" >&2
  exit 1
fi

ACCESS_TOKEN=$(echo "$RESPONSE" | jq -r '.access_token')
REFRESH_TOKEN=$(echo "$RESPONSE" | jq -r '.refresh_token')
EXPIRES_IN=$(echo "$RESPONSE" | jq -r '.expires_in')

if [[ -z "$ACCESS_TOKEN" || "$ACCESS_TOKEN" == "null" ]]; then
  echo "ERROR: response did not contain an access_token:" >&2
  echo "$RESPONSE" >&2
  exit 1
fi
if [[ -z "$REFRESH_TOKEN" || "$REFRESH_TOKEN" == "null" ]]; then
  echo "ERROR: response did not contain a refresh_token. This usually means" >&2
  echo "you've authorized this app before and Google didn't re-issue one." >&2
  echo "Revoke access at https://myaccount.google.com/permissions and retry." >&2
  exit 1
fi

EXPIRES_AT=$(( $(date +%s) + EXPIRES_IN ))

cat >"$TOKENS_FILE" <<EOF
{
  "access_token": "$ACCESS_TOKEN",
  "refresh_token": "$REFRESH_TOKEN",
  "expires_at": $EXPIRES_AT
}
EOF
chmod 600 "$TOKENS_FILE"

echo
echo "Success. Tokens saved to $TOKENS_FILE"
echo "You can now run ./log-workout.sh"
echo
echo "NOTE: if your Google Cloud OAuth client's publish status is 'Testing'"
echo "(APIs & Services > Google Auth Platform > Audience), Google caps the"
echo "refresh token's lifetime at ~7 days for these scopes. Switch it to"
echo "'In production' to avoid that — no app verification required for"
echo "personal use. If log-workout.sh ever starts failing with exit code 3,"
echo "re-run this script."
