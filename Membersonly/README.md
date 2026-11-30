# Members and stats site

This folder is the new members-only site. It uses the public site's existing title, section tabs, page tabs, and stylesheet so the header and visual design stay consistent. The original `squash` folder is a read-only reference and is not changed or loaded by this site.

## Folder guide

- `index.html` — shared-style page shell for the signed-in site.
- `app.js` — checks Supabase sign-in, controls section/page tabs, and handles sign-out.
- `config.js` — public sections plus the Members and Stats sections and their page tabs.
- `styles.css` — styles for member account and statistics content; the shared public stylesheet is loaded separately.
- `elements/account/` — signed-in account and log-out control in the top bar.
- `pages/members/` — account settings, personal competition standings, community forum, points and level powers, shared avatar controls, and admin pages.
- `pages/stats/` — member-facing statistics pages, linked player profiles, profile messages, and friend controls.

## Sections

The three public sections remain first. The signed-in site adds **Members** and **Stats**. The Members section has **My Account**, **My Competitions**, **Community**, **Points**, and an **Admin** tab that is only rendered for administrator accounts. Community is shown only when the signed-in member has a linked player profile. My Account contains account, password, avatar, and guardian controls; My Competitions shows personal standings; Points shows the member's website points and unlocked progression powers; the Admin tab contains member/player matching, parent-link review, avatar review, and spreadsheet import tools. The Stats section has an overview, leaderboard, competition tabs, and linked player profiles.

The member and stats sections are displayed only after Supabase confirms an active sign-in session. Session authentication is shared with `loginsystem` on the same website origin. **My Competitions** is available to every signed-in member next to **My Account**.

## My Account and junior links

My Account is for membership and account controls only; personal standings and competition results live in **My Competitions**. Members can change their password, manage the competition-name privacy choice, and review their community-avatar status. A member can submit their own avatar at level 5 or above; the private image is not displayed until an administrator or moderator approves it. The current approved avatar stays visible while a replacement is awaiting review.

A parent submits the junior member's account email from My Account. This request is sent to the administrators, who verify it and choose the matching account in **Members → Admin → Review parent link requests**. The junior does not need to accept. Linked junior accounts appear in the parent's My Account, where the parent can enable or disable that junior's forum access and submit an avatar for review. The junior keeps their own password and posts only while signed in to their own account.

Run `loginsystem/supabase/migrations/009_account_guardians_avatars.sql` after migrations 006–008. It creates the administrator-approved guardian links, avatar review queue, and private Supabase Storage bucket. It does not expose pending images to forum members. The account/password update uses Supabase Auth; the level threshold and avatar review permissions are also enforced in database functions and Storage policies.

## My Competitions

The personal standings page shows each season where the linked player has a competition score, their place and score, and up to 10 ranked players above and below them. The ordering uses recorded competition places when available, then competition points as a tie-breaker; rows without a recorded place are ordered by points. Members who hide their name remain anonymous in other players' tables, while the signed-in member's own row is labelled **You**.

Run `loginsystem/supabase/migrations/005_my_competition_neighborhoods.sql` in the Supabase SQL Editor after the earlier member-stat migrations. The function only returns results surrounding the authenticated member's own linked player profile.

## Friends

The Friends tab lists players a member has added, with their approved avatar, name, level, points and rank. Public player profiles link through to the Stats profile page; friends who have hidden their competition profile appear by their account display name without a profile link. Members can remove friends from the list. Adding a friend is available from any public player profile, including players who have not registered, and follows the configured `add_friend` level and friend-cap rules. Apply `loginsystem/supabase/migrations/015_member_friends_list.sql` after migrations 011–014, then apply migration 016.

## Points and level powers

The Points tab shows the member's total website points, the points remaining until their next level, the per-competition/per-season breakdown from their imported results, and a permanent timestamped history of progress. The most recent updates appear first; **View full history** reveals older updates. Entries link point changes to competitions and retain congratulations events when the member levels up. These records are stored separately from the replaceable current stats tables and are appended to on later imports.

Run `loginsystem/supabase/migrations/010_member_points_summary.sql` after migrations 006–009. Its authenticated database function returns only the signed-in member's linked-player summary and results.

Administrators automatically receive every progression power currently marked active, regardless of their level or whether their player profile is linked. Admins can also open the Community page without a linked player profile. The Points tab lists all active powers for administrators; inactive or unfinished powers remain unavailable. This is enforced by the database. Run `loginsystem/supabase/migrations/013_admin_progression_powers.sql` after migration 012.

## Player profiles, shouts, and friends

Named players in the Stats scoreboards link to their player profile. Names hidden by a member's privacy setting stay anonymous and are not linked. Profiles show an approved avatar or a `?` placeholder, the player role, level, points, and the five most recent progress changes; **View full history** reveals older permanent updates, including competition point details and level-up events. The shout box also shows the latest five messages and has its own full-history option. Shout boxes and friend profiles also work for competition players who have not registered; leaving a message still requires a linked player account at level 3. Administrators can delete shouts. Adding a friend requires level 1; each player's friend-list capacity is their current level multiplied by two, plus five. Members can remove a friend from that player's profile or their Friends tab. Profile shouts, friend relations, and avatar access are protected by authenticated database functions and storage policies.

The powers are registered in `community_progression_rules`: `add_friend` at level 1 and `leave_profile_shout` at level 3. Both are also listed in `007_community_progression_rules.sql`, so future level-rule edits can be made in the existing progression file. Add `loginsystem/supabase/migrations/011_player_profiles_social.sql` after migration 010. It updates the scoreboard views to include a profile key only when the name is visible, and provides the profile, shout, and friend functions.

Run `loginsystem/supabase/migrations/012_shout_notifications_and_moderation.sql` after migration 011. This makes shouts attach to player keys (including unregistered players), adds administrator-only deletion, and adds a default-off email preference under **Members → My Account**. To deliver emails, deploy `loginsystem/supabase/functions/community-shout-notification/index.ts` with `supabase functions deploy community-shout-notification`, then add `RESEND_API_KEY`, `SHOUT_EMAIL_FROM` (a verified Resend sender), and `SITE_URL` under the Supabase project's Edge Function secrets. Supabase supplies `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` to deployed functions. The function uses Resend; without these delivery settings, the preference can still be saved but no email is sent.

## Community forum

The Community tab uses a classic topic list. Members open a topic to read posts in chronological order; each post has a linked-player profile panel with initials, site level, post count, and an Admin or Moderator badge where applicable. Forum authors are derived from their linked competition player record (falling back to their member display name); author names are separate from the competition-stat name-hiding setting. A linked player profile is required to enter the forum.

Members at the configured level can start topics and reply. Editing your own posts unlocks at level 2. Administrators and moderators can remove posts, lock or unlock a topic, and sticky or unsticky a topic. Administrators appoint or remove moderators from the Admin tab; only linked player accounts can be appointed. Administrators and moderators can review submitted avatars from the Community page or Admin page. Approved avatars appear in forum profile panels. Additional level rewards are listed but marked inactive in the progression rules.

Run `loginsystem/supabase/migrations/006_community_forum.sql`, then `007_community_progression_rules.sql`, then `008_community_moderation.sql`, then `009_account_guardians_avatars.sql` in the Supabase SQL Editor after the member-access and competition-stat migrations. The short `007_community_progression_rules.sql` file is the easy-to-edit level rules list: change the number beside an ability and rerun that file to update the threshold. Migration 009 also updates the avatar rule to level 5, so existing installations receive the threshold change when they apply it. Live abilities are enforced in the database, not just hidden in the page. The current live rules are topic creation at level 1, replies at level 1, editing your own posts at level 2, and avatar submissions at level 5. Additional rewards are listed as inactive until their features are built.

## Stats data

The competition pages read imported results from the protected `member_competition_stats` view, and the leaderboard and player directory use protected Supabase views. They do not load the old public JSON files or embed Google Sheets. Player names are shown unless a linked member explicitly checks “Hide my name”; that choice anonymises the results and removes the player from the named profile directory.

The Wednesday Handicap table uses its actual spreadsheet score and includes each season's placing, games played and won, first- and second-place finishes, and weeks played. The Junior Handicap table uses its actual spreadsheet score and includes weeks played. Both tables open on the newest season, can be filtered by season or player, and can be sorted by selecting a column heading. Choosing **All seasons** combines totals by player and recalculates place from the combined score. Box Leagues displays its all-time place, player, seasons played, matches played and won, league points, highest box, and league championships together in a sortable table; Points is the default descending sort. Members who hide their name still appear as “Anonymous player”; those entries remain separate in the combined view. The separate website points used for the overall member leaderboard are not shown in these competition tables.

The Stats overview's **Recent player updates** records points gained, leaderboard rank changes, and level-ups between spreadsheet imports; it does not guess recency from season names or keep duplicate copies of the full results tables. Run `loginsystem/supabase/migrations/014_stats_activity_feed.sql` after migrations 012 and 013, then run `loginsystem/supabase/migrations/015_member_friends_list.sql`, `016_social_profiles_and_progress_history.sql`, and `017_permanent_player_progress_history.sql` in order. Migration 017 preserves the activity history independently of the current competition tables, records the competitions associated with each changed player, and adds full-history RPCs for profiles and Points. New activity is appended on each successful spreadsheet refresh and existing activity rows are not deleted by the import. If there are no previous summaries, the first import establishes the baseline and does not create historical point deltas.

An administrator can refresh the data from **Members → Admin → Update from spreadsheets**. The importer reads the spreadsheet IDs and season tabs from the existing `squash/scripts/configuration.js` as a read-only source, calculates points using the historic points rules, and replaces the Supabase competition data in one database transaction. It also builds the overall level and ranking summaries. The Admin tab and import action are only available for accounts with the Supabase `admin` role.

The importer preserves the historic Squash Levels Team Challenge points calculation. The old source configuration calls its score column `points`, while the old calculator reads `score`; changing that mismatch would change existing leaderboard totals, so it has not been silently altered here.

Before using the import button, run `loginsystem/supabase/migrations/002_member_stats_import.sql`, `003_allow_member_stats_refresh.sql`, and `004_show_names_unless_opted_out.sql` in the Supabase SQL Editor. The third migration updates the import function to meet Supabase's safe-update rule; the fourth applies the name-sharing default and corrected views. The first migration's administrator-promotion SQL must also have been applied for the importing account. The importer will not replace any existing records if fetching the source sheets fails.

The original Google sheets are currently published. Importing protects the copy served by this member site, but it does not revoke the old public spreadsheet URLs. To make the data genuinely members-only, change those source sheets' sharing/publishing settings after verifying imports and confirming nothing else relies on their public links.

For local testing with Live Server, open `membersonly/index.html` from the workspace root. If no member is signed in, the site sends them to the sign-in page. The production sign-in address is `https://communitysquash.github.io/squash/loginsystem/index.html`, and the member area is `https://communitysquash.github.io/squash/Membersonly/index.html`. Keep the Supabase project URL and publishable key unchanged when only the GitHub Pages account or repository address changes.
