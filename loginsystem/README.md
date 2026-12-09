# Member sign-in system

This folder contains the sign-in and account-creation source. The public site's login and sign-up buttons open these forms. After successful sign-in, members are sent to the updated site in `../membersonly/`.

## What is included

- `index.html` — sign-in, sign-up and password reset forms.
- `app.js` — Supabase Auth; sends signed-in members to `../membersonly/`.
- `config.js` — this project's Supabase URL and public publishable-key setting.
- `styles.css` — the member-area visual style.
- `supabase/migrations/001_member_access.sql` — database tables, policies, anonymised stats view and admin-only account matching functions.

## Account and stats behaviour

- A new account signs up with an email and a password chosen by the member.
- Email verification is required when enabled in Supabase Auth settings. Passwords are never emailed; resets use a one-time link.
- Any verified account can sign in to the member area whether or not an administrator has linked it to a competition player profile.
- Any verified member can read the shared competition stats view.
- The "Hide my name" checkbox starts unchecked. Names are shown unless a member explicitly checks it; their stats remain visible to members as `Anonymous player`.
- A member can change this choice later in account settings. The database stores whether a name may be shown, so existing account choices are preserved when the checkbox wording is reversed.
- Only an administrator can use the screen to link a member to a player key.
- The raw competition table has no browser-readable policy. The historic-stats import function only permits administrators to replace its data.
- The personal level, total points and rank come from a separate protected summary view for the signed-in member's manually linked player record.
- Member account details, settings, and stats pages now live in the `membersonly` folder.

## Supabase setup needed before testing sign-in

1. In Supabase, open **SQL Editor**, paste in `supabase/migrations/001_member_access.sql`, and run it. Afterward, run `supabase/migrations/002_member_stats_import.sql`, `supabase/migrations/003_allow_member_stats_refresh.sql`, and `supabase/migrations/004_show_names_unless_opted_out.sql` to enable the protected historic-stats import and views.
2. In **Project Settings → API**, copy the **publishable** key (or legacy `anon` key) into `publishableKey` in `config.js`. This key is designed for browser use with the database policies in place. Never use a secret or service-role key in this file.
3. In **Authentication → URL Configuration**, set the production **Site URL** to `https://communitysquash.github.io/squash/`. Add `https://communitysquash.github.io/squash/**` to the allowed redirect URLs. Keep your local test URL (for example `http://127.0.0.1:5500/loginsystem/`) in the allow list while testing locally. The sign-up and password-reset flows send the user back to the login page they started from, so the production redirect must be allowed.
4. In **Authentication → Providers → Email**, leave email confirmation enabled for normal use.
5. Apply the commented administrator-promotion SQL at the bottom of the migration after creating and verifying your own first account.

Supabase's built-in email sender is only for testing and has restrictions. Before inviting real members, configure a transactional email provider in **Authentication → SMTP Settings**.

## Historic competition data

`competition_stats` starts empty. An administrator can import and refresh historic results from **Stats → Overview** in the new members site. Importing uses the public spreadsheet source tabs in the old squash configuration, but saves the imported copy in protected Supabase tables. Never put a service-role key in website code.

The source files can be tested locally first. Publishing and connecting these screens to the GitHub Pages repository are later steps.

The current links assume `Public`, `loginsystem`, and `membersonly` are sibling folders during local development. The original `squash` pages and data are retained separately as a reference and are not linked into the new site.

## Team match stats

The [031 team stats migration](./supabase/migrations/031_team_match_stats.sql) adds the protected Teams summary. The [032 match details migration](./supabase/migrations/032_team_player_match_details.sql) adds each player's date, opponent, teams, division name and number when available, string position, and match result. Since migration 031 is already applied, apply migration 032 next.

The [033 team results activity migration](./supabase/migrations/033_team_results_activity_feed.sql) adds new or changed LeagueMaster matches to the Stats overview and player feeds. Apply it after migration 032.

The [refresh-team-stats Edge Function](./supabase/functions/refresh-team-stats/index.ts) and its [shared LeagueMaster parser](./supabase/functions/_shared/team-stats-parser.js) must also be deployed from this folder with `supabase functions deploy refresh-team-stats`. Applying a database migration does not deploy this function. The Admin spreadsheet refresh invokes it; if it is missing or LeagueMaster is unavailable, the spreadsheet import still succeeds and the previous Teams snapshot remains unchanged. The function only saves after the complete scrape succeeds. The Admin status reports player and match counts on success or the scrape error and setup checks on failure.
