#!/bin/bash

# This script posts a workout using the Strava API.

# Import Strava API URL
source /home/nic/scripts/spenkpump/strava-config

# Initialize workout variables
workout_date="$(date -Iseconds)"  # current date and time in ISO 8601 format 
workout_name="Cardio Session (SpenkPump)"
workout_type="Elliptical"
workout_duration="3600"  # duration in seconds
workout_distance="7050"  # distance in meters

# Generate a new Strava access token
strava_access_token="$($script_dir/get-access-token.sh)"

response=$(curl -s -X POST "$strava_api_url" \
    -H "Authorization: Bearer $strava_access_token" \
    -d "name=$workout_name" \
    -d "sport_type=$workout_type" \
    -d "start_date_local=$workout_date" \
    -d "elapsed_time=$workout_duration" \
    -d "distance=$workout_distance" \
    -d "trainer=1")

if ! echo "$response" | grep -q '"resource_state":3'; then
    curl -d "SpenkPump: failed to post workout. $response" ntfy.sh/spenkpump-alerts
fi
