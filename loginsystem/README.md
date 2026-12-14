# Member sign-in system

This folder contains the sign-in and account-creation source. The public site's login and sign-up buttons open these forms. After successful sign-in, members are sent to the updated site in `../membersonly/`.

## What is included

- `index.html` — sign-in, sign-up and password reset forms.
- `app.js` — Supabase Auth; sends signed-in members to `../membersonly/`.
- `config.js` — this project's Supabase URL and public publishable-key setting.
- `styles.css` — the member-area visual style.
- `supabase/migrations/000_baseline_2026-12-14_part1–4.sql` — squashed
  baseline of migrations 001–064 (fresh databases only; originals in
  `supabase/migrations/archive-001-064/`): database tables, policies,
  anonymised stats views, admin-only account matching functions, and
  everything built on them since.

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

1. In Supabase, open **SQL Editor** and run `supabase/migrations/000_baseline_2026-12-14_part1.sql` through `part4.sql` in order (fresh databases only — the production database already has these applied; run only numbered migrations from 065 onwards there).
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

The [034 team competitions migration](./supabase/migrations/034_team_competitions.sql) separates Main, Ladies, and Racketball result snapshots while retaining current data as Main. Apply it after migration 033.

The [refresh-team-stats Edge Function](./supabase/functions/refresh-team-stats/index.ts) and its [shared LeagueMaster parser](./supabase/functions/_shared/team-stats-parser.js) must also be deployed from this folder with `supabase functions deploy refresh-team-stats`. Applying a database migration does not deploy this function. The Admin spreadsheet refresh invokes it to scrape Main player histories and played players from the current Ladies nominations page. The nominations title is checked to prevent a page for another competition from being stored as Ladies. Each competition's snapshot is only replaced after its scrape succeeds. The Admin status reports per-competition player and match counts or the scrape error.

Apply [migration 035](./supabase/migrations/035_community_points_rules.sql) after migration 034. It stores the latest Google Sheet rule snapshot in Supabase, makes the historic competition import calculate points from those rules in SQL, and rebuilds the combined totals and team appearance points. Apply [migration 036](./supabase/migrations/036_fix_community_points_summary_refresh.sql) after 035 to fix summary replacement for databases that reject unqualified `DELETE` statements. The Admin **Update rules spreadsheet** action synchronizes the scoring rules and titles and recalculates Community Points from stored competition results. **Update stats and team data** separately imports results using the saved rules and refreshes team data. Deploy `refresh-team-stats` again after applying migration 035 so a team refresh also recalculates Community Points from each saved match's team multiplier.

Apply [migration 037](./supabase/migrations/037_admin_player_profile_merges.sql) after migration 036 to enable administrator-only player profile merges. A merge moves historical results into the profile you keep, combines team summaries, and saves an alias so future spreadsheet and LeagueMaster imports for the other name route to the kept profile. If both player profiles are linked to separate member accounts, unlink one before merging; this tool combines player results and does not combine sign-in accounts.

Apply [migration 038](./supabase/migrations/038_player_merge_management.sql) after migration 037. It makes old player links resolve to the kept profile, adds admin controls to mark false name matches and undo supported merges, and lets a linked member choose which merged name they prefer. Merges created before migration 038 have no saved undo snapshot and cannot be reversed by its undo tool. Apply [migration 039](./supabase/migrations/039_fix_player_merge_exclusion.sql) after 038 to fix saving false-match exclusions.

Apply [migration 041](./supabase/migrations/041_community_titles.sql) after migration 040, then apply [migration 042](./supabase/migrations/042_member_title_unlocks.sql). Migration 042 seeds **Community Member** at rank 100 and 1 CP if needed, associates awards with member accounts, grants and selects the default title for existing linked members and future links, and records new unlocks in the player's activity feed. Apply [migration 043](./supabase/migrations/043_allow_zero_title_ranks.sql) after 042; it permits rank 0 in the spreadsheet and title catalogue. Run **Update rules spreadsheet** after migration 043. Then apply [migration 044](./supabase/migrations/044_automatic_community_titles.sql) to enable automatic team, Ladies, Box League 1, completed-season winner/runner-up, and moderator titles. It checks existing data once. The Player Feed shows a styled congratulations panel; the Stats overview lists the unlocked title, rank, and CP in a concise activity row. The newest season stored for a seasonal competition is treated as current and is not awarded until a newer season appears. The Admin award form uses the spreadsheet catalogue without rendering the full list. Admin accounts can select any catalogue title in My Account; other members can select their awarded titles. Award CP is snapshotted in the ledger and included in the standard Community Points rebuilds, so spreadsheet refreshes do not erase granted points or retroactively change prior awards. Apply [migration 045](./supabase/migrations/045_stable_competition_stats_pagination.sql) to expose a unique result ID for reliable standings pagination. Apply [migration 046](./supabase/migrations/046_spreadsheet_tie_break_rankings.sql) to use the spreadsheet's `place` column when competition scores are tied. Apply [migration 047](./supabase/migrations/047_admin_title_award_feed_announcements.sql) so administrator-awarded titles include their title details in Player Feed announcements without changing their points. Apply [migration 048](./supabase/migrations/048_admin_progress_preview.sql) for the admin-only **Competition stats (new system)** preview. It creates a separate `community_progress_messages` store that saves only reportable progress — points earned, team results, title unlocks and level-ups. A rank change on its own saves no message. Existing history is copied into the store once when the migration runs, and later refreshes add messages automatically. The live Stats overview and feeds are unchanged. Apply [migration 049](./supabase/migrations/049_no_rank_only_activity_updates.sql) after 048 so the points rebuild itself stops recording rank-only changes (and points decreases on their own) as activity in the first place; only points gained, a competition gaining points, or a level-up writes an update row. Rows already in the old history are left in place, but the messages store never uses them. Apply [migration 050](./supabase/migrations/050_player_feed_messages.sql) so the player profile feed reads the messages store in the same clean shape, and [migration 051](./supabase/migrations/051_live_stats_overview_messages.sql) so signed-in members can load the Stats overview from the messages store. With 050 and 051 applied, the Stats overview and the Player Feed no longer use the old recent/player activity readers, and the former admin preview panel has been removed. Apply [migration 052](./supabase/migrations/052_coach_sessions.sql) to add coach-created session pages: the Admin **Mark's sessions** button copies every tab of Mark's Community Squash spreadsheet into `community_coach_sessions`, and the public site adds one tab per saved session in the Racketball section after Racketball Night, built from the stored values in the standard session layout. Apply [migration 053](./supabase/migrations/053_scoped_tool_access.sql) for scoped tool access: administrators keep every tool, while other members can be granted a single tool (for example Mark's coach sessions for his spreadsheet) through the Grant/Revoke buttons beside the tool's title in the Admin panel (administrators only). Granted members only see their tools, and the database checks the same grant before saving.
