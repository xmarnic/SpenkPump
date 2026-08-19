#!/bin/bash

# Import client_id, client_secret, and refresh_token from config file
source "/home/nic/scripts/spenkpump/strava-config"

# Get a new access token using the refresh token
response=$(curl -s -X POST $strava_token_url \
  -d client_id=$client_id \
  -d client_secret=$client_secret \
  -d refresh_token=$refresh_token \
  -d grant_type=refresh_token)

echo $response | grep -o '"access_token":"[^"]*"' | cut -d'"' -f4

