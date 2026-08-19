# spenkpump

Logs a morning elliptical workout to Fitbit automatically, using a
self-authorized Fitbit "Personal" OAuth app (your own account only — no
app review needed).

Replaces the previous Strava-based version (see git history) after Strava
paywalled API access.

## Dependencies

`bash`, `curl`, `jq`, `openssl` (for PKCE), and coreutils `base64`. All of
these are preinstalled on a standard Ubuntu server/desktop image.

## 1. Register a Fitbit app

1. Go to https://dev.fitbit.com/apps/new and log in.
2. Fill out the form:
   - **OAuth 2.0 Application Type**: `Personal`
   - **Redirect URL**: `http://localhost:8080/callback`
   - **Default Access Type**: `Read & Write`
   - Everything else (name, description, website, organization) can be
     anything — it's never shown to anyone but you.
3. Save. You'll get a **Client ID** and **Client Secret** — keep the
   secret private, `setup.sh` will ask for it next.

Scope requested by this project: `activity` (read + write), which is all
that's needed to look up activity types and create activity log entries.

## 2. Run setup (one time)

```
./setup.sh
```

This will:
- Prompt for your Client ID / Client Secret and save them to
  `~/.config/fitbit-logger/config.json`
- Print an authorization URL for you to open in a browser and approve
- Ask you to paste back the `code` from the redirect URL (the redirect
  target is `localhost:8080`, which won't load — that's expected, the
  `code` param is in the browser's address bar)
- Exchange that code for an access token + refresh token and save them to
  `~/.config/fitbit-logger/tokens.json`

Both files are created with `chmod 600` and are **not** stored in this
repo (see `.gitignore`).

## 3. Run it

```
./log-workout.sh
```

Defaults to today's date, 06:30 start time, 30 minute duration. Override
with flags:

```
./log-workout.sh --date 2026-08-19 --start 06:45 --duration 45
```

What it does on each run:
1. Refreshes the Fitbit access token using the stored refresh token
   (Fitbit access tokens last ~8h; refresh tokens rotate on every use —
   the new refresh token is persisted immediately after each refresh).
2. Resolves the Fitbit `activityId` for "Elliptical" via the activity
   search endpoint the first time it runs, and caches it to
   `~/.config/fitbit-logger/activity-id.cache` so subsequent runs skip
   the lookup.
3. POSTs a new activity log entry to Fitbit.

All runs append a timestamped line to
`~/.config/fitbit-logger/log-workout.log`, and errors also go to stderr.
Exit codes: `0` success, `1` config/setup missing, `2` network failure,
`3` token refresh failure (re-run `setup.sh` if your refresh token was
revoked), `4` activity lookup failure, `5` activity log POST failure.

## 4. Automate with cron

Run daily on weekday mornings, after your workout, with output captured
for debugging:

```
crontab -e
```

Add (adjust the path and desired time — this fires at 7:15am Mon–Fri,
after a 6:30am/30min workout has actually happened):

```
15 7 * * 1-5 /path/to/spenkpump/log-workout.sh >> /home/YOUR_USER/.config/fitbit-logger/cron.log 2>&1
```

`log-workout.sh` already writes its own timestamped log to
`~/.config/fitbit-logger/log-workout.log` regardless of how it's invoked,
so the redirect above is mainly a safety net for output cron would
otherwise mail you or drop silently. Check either file if a run seems to
have failed silently.

## Files

- `setup.sh` — one-time OAuth setup
- `log-workout.sh` — daily logging script
- `.gitignore` — keeps `config.json` / `tokens.json` / cache / logs out
  of version control (they also live outside this repo, under
  `~/.config/fitbit-logger/`, as a second layer of protection)
