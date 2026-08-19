#!/bin/bash
# One-time setup: register a Fitbit "Personal" OAuth app and perform the
# initial authorization code exchange. Run this once, then use
# log-workout.sh going forward.

set -euo pipefail

CONFIG_DIR="${FITBIT_LOGGER_CONFIG_DIR:-$HOME/.config/fitbit-logger}"
CONFIG_FILE="$CONFIG_DIR/config.json"
TOKENS_FILE="$CONFIG_DIR/tokens.json"

AUTHORIZE_URL="https://www.fitbit.com/oauth2/authorize"
TOKEN_URL="https://api.fitbit.com/oauth2/token"
REDIRECT_URI="http://localhost:8080/callback"
SCOPE="activity"

for bin in curl jq; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "ERROR: '$bin' is required but not installed." >&2
    exit 1
  fi
done

mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"

cat <<'EOF'
=== Fitbit Personal App Setup ===

1. Go to https://dev.fitbit.com/apps/new and log in with your Fitbit account.
2. Fill out the form:
     - Application Name:     anything, e.g. "spenkpump-logger"
     - Description:          anything
     - Application Website:  anything, e.g. https://example.com
     - Organization:         your name
     - Organization Website: anything
     - OAuth 2.0 Application Type: Personal
     - Redirect URL:         http://localhost:8080/callback
     - Default Access Type:  Read & Write
3. Save it. You'll be shown an OAuth 2.0 Client ID and a Client Secret.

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

# --- PKCE (Fitbit requires it on the authorization code grant) ---
CODE_VERIFIER="$(openssl rand -base64 96 | tr -d '\n=+/' | cut -c1-64)"
CODE_CHALLENGE="$(printf '%s' "$CODE_VERIFIER" | openssl dgst -sha256 -binary | openssl base64 | tr -d '=' | tr '+/' '-_' | tr -d '\n')"

# REDIRECT_URI is a fixed literal, so it's percent-encoded by hand here
# rather than pulling in a URL-encoding dependency.
REDIRECT_URI_ENCODED="http%3A%2F%2Flocalhost%3A8080%2Fcallback"

AUTH_URL="${AUTHORIZE_URL}?response_type=code&client_id=${CLIENT_ID}&redirect_uri=${REDIRECT_URI_ENCODED}&scope=${SCOPE}&code_challenge=${CODE_CHALLENGE}&code_challenge_method=S256"

cat <<EOF

=== Authorize this app ===

Open this URL in your browser, log in, and click "Allow":

${AUTH_URL}

Your browser will then redirect to something like:
  http://localhost:8080/callback?code=XXXXXXXX#_=_

Nothing is listening on localhost:8080, so the page will fail to load —
that's expected. Copy the value after "code=" (up to the next "&" or "#"),
or just paste the whole redirected URL below and it'll be extracted.

EOF

read -rp "Paste the code or full redirect URL: " RAW_INPUT

# Extract code= value whether given a bare code or a full URL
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

BASIC_AUTH="$(printf '%s:%s' "$CLIENT_ID" "$CLIENT_SECRET" | base64 -w0)"

HTTP_STATUS=$(curl -s -o /tmp/fitbit-setup-token-response.$$ -w '%{http_code}' -X POST "$TOKEN_URL" \
  -H "Authorization: Basic $BASIC_AUTH" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  -d "client_id=$CLIENT_ID" \
  -d "grant_type=authorization_code" \
  -d "redirect_uri=$REDIRECT_URI" \
  -d "code=$AUTH_CODE" \
  -d "code_verifier=$CODE_VERIFIER")

RESPONSE="$(cat /tmp/fitbit-setup-token-response.$$)"
rm -f /tmp/fitbit-setup-token-response.$$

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
