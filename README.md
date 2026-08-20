# spenkpump

Logs a morning elliptical workout to the **Google Health API** (Fitbit's
successor platform, since Fitbit's legacy Web API sunsets September 2026)
automatically, using a personal Google Cloud OAuth 2.0 client on your own
account only.

This feeds into Fitbit/Google Health, which is one of the sources my
employer's wellness platform (Motivation Alliance) can read from.

Replaces the original Strava-based version (see git history) after Strava
paywalled API access, and an intermediate Fitbit-legacy-API version (also
in git history) that was obsoleted mid-build by Fitbit's platform migration.

## Dependencies

`bash`, `curl`, `jq`, coreutils `date`. All preinstalled on a standard
Ubuntu server/desktop image.

## 1. Register a Google Cloud OAuth client

1. Go to https://developers.google.com/health/setup and click "Enable the
   API and get an OAuth 2.0 Client ID".
2. Create (or pick) a Google Cloud project.
3. When asked "Where are you calling from?", choose **Web Server**.
4. **Authorized redirect URI**: `https://www.google.com` — a literal
   Google-owned domain, not a server you run. It's a documented trick for
   non-hosted apps: the authorization code lands in your browser's address
   bar after redirect, so nothing needs to actually be listening there.
5. Configure the OAuth consent screen as **External** / **Testing**, and
   add your own Google account as a test user. This keeps it self-service
   with no Google app review, same spirit as Fitbit's old "Personal" app
   type.
6. Copy the **Client ID** and **Client Secret** (also available in the
   downloaded `credentials.json`, under `.web.client_id` / `.web.client_secret`).

Scopes requested by this project:
`googlehealth.activity_and_fitness.readonly` (to resolve your account's
Health user ID) and `googlehealth.activity_and_fitness.writeonly` (to
create the workout entry).

**Refresh token lifetime**: check the OAuth client's publish status under
**APIs & Services → Google Auth Platform → Audience** in the Cloud
Console. If it's **"Testing"**, Google caps refresh token lifetime at
~7 days for these scopes, and `log-workout.sh` will start failing with
exit code 3 weekly until you re-run `setup.sh`. Switching the status to
**"In production"** removes that cap — no app verification needed for
this, verification is a separate, optional (and for restricted scopes
like health data, expensive — $500–$4,500/year for a required annual
third-party security assessment) process that's only needed if you want
the "unverified app" warning to go away, which isn't worth it for a
single-user personal script. If the client's already "In production"
(check first — it may default there), the 7-day cap doesn't apply and
you can ignore this whole section.

## 2. Run setup (one time)

```
./setup.sh
```

This will:
- Prompt for your Client ID / Client Secret and save them to
  `~/.local/share/spenkpump/config.json`
- Print an authorization URL to open in a browser and approve (you'll see
  an "unverified app" warning first — click through via Advanced → "Go to
  [app] (unsafe)"; expected for a personal Testing-mode app)
- Ask you to paste back the `code` from the `https://www.google.com/?code=...`
  redirect
- Exchange that code for an access token + refresh token and save them to
  `~/.local/share/spenkpump/tokens.json`

Both files are created with `chmod 600` and are **not** stored in this
repo (see `.gitignore`) — nor are `credentials.json` / `secrets.txt` if
you keep copies of those around from the Google Cloud console.

## 3. Run it

```
./log-workout.sh
```

Defaults to right now for date/start time (i.e. logs a workout that just
ended), 50 minute duration, 4.68 mile distance, 128 bpm average heart
rate, 215 lb body weight (used to compute calories). Override with
flags:

```
./log-workout.sh --date 2026-08-19 --start 06:45 --duration 45 \
  --distance-miles 4.5 --avg-hr 130 --weight-lbs 215
```

What it does on each run:
1. Refreshes the Google access token using the stored refresh token
   (access tokens last ~1h; Google generally does **not** rotate the
   refresh token on each use, unlike Fitbit's old API, but the script
   persists a new one if Google ever sends one).
2. Resolves your Google Health user ID via `users/me/identity`.
3. Creates an `exercise` data point with `exerciseType: "ELLIPTICAL"` for
   the given start/end time — no activity-ID lookup needed; Google Health
   API takes a literal enum string instead of Fitbit's old numeric
   activity catalog ID.

All runs append a timestamped line to
`~/.local/state/spenkpump/spenkpump.log`, and errors also go to stderr.
Exit codes: `0` success, `1` config/setup missing, `2` network failure,
`3` token refresh or identity lookup failure (re-run `setup.sh` if your
refresh token expired or was revoked), `4` activity create failure.

## 4. Automate with cron

Since the script defaults to "right now" for date/start time, schedule
cron for whenever your workout actually *starts* (not after it ends) —
the logged interval will run from that moment to `+50min` (or whatever
`--duration` you pass), with output captured for debugging:

```
crontab -e
```

Add (adjust the path and desired time — this fires at 6:30am Mon–Fri,
matching when the workout starts):

```
30 6 * * 1-5 /path/to/spenkpump/log-workout.sh >> /home/YOUR_USER/.local/state/spenkpump/cron.log 2>&1
```

`log-workout.sh` already writes its own timestamped log to
`~/.local/state/spenkpump/spenkpump.log` regardless of how it's invoked, so
the redirect above is mainly a safety net for output cron would otherwise
mail you or drop silently. Check either file if a run seems to have
failed silently — and check for exit code 3 in particular, since that
usually means the refresh token needs a fresh `setup.sh` run (see the
Testing-mode caveat above).

## Files

- `setup.sh` — one-time OAuth setup
- `log-workout.sh` — daily logging script
- `.gitignore` — keeps `config.json` / `tokens.json` / `credentials.json`
  / `secrets.txt` / logs out of version control (the real credentials
  also live outside this repo, under `~/.local/share/spenkpump/`, as a
  second layer of protection; logs live separately under
  `~/.local/state/spenkpump/`, since they're disposable and shouldn't be
  swept up by a `~/.config` backup)
