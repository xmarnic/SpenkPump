#!/bin/bash

client_id="REDACTED"
client_secret="REDACTED"
code="REDACTED"

strava_token_url="https://www.strava.com/oauth/token"

curl -X POST $strava_token_url \
  -d client_id=$client_id \
  -d client_secret=$client_secret \
  -d code=$code \
  -d grant_type=authorization_code

