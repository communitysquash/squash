# Architecture — how the site fits together

Read `AGENTS.md` first (working rules, deploy flow, migrations). This file is
the map of the system as built. Keep both current when behaviour changes.

## Shape of the site

Plain HTML/CSS/JS, ES modules, **no build step**. Three browser apps share
one Supabase database:

- `Public/` — signed-out site. Sections/pages in `Public/config.js`; page
  renderers in `Public/pages/<section>/*.js`, registered in
  `Public/pages/page-content.js`. Coach-session tabs are additional pages
  generated from database rows (see below).
- `Membersonly/` — signed-in members area (`app.js` shell). Sections mirror
  the public ones plus `stats` and `members`. Stats pages are render
  functions in `Membersonly/pages/stats/`; Admin loads only inside here.
- `Admin/` — admin panel, loaded only in the members area.
- `loginsystem/` — sign-in app plus **all database migrations** and Edge
  Functions. Migrations `001`–`064` are squashed into the dated baseline
  (`000_baseline_2026-12-14_part1–4.sql`, fresh databases only; originals
  archived in `migrations/archive-001-064/`). New migrations continue at
  `065`, run manually in the Supabase SQL Editor in order; never edit an
  applied one. `docs/function-index.md` maps each function/view to its
  latest definition.
- `shared/` — dependency-free helpers imported by all three apps:
  `html.js` (`escapeHtml`, `playerProfileLink`) and `data.js` (`loadRows`,
  the paged whole-view reader). Do not copy-paste new local copies.
- `squash/scripts/configuration.js` — legacy folder kept because live code
  imports the competition/season registry fallback from it. Most other
  legacy folders at the root are pre-rebuild site copies, not live code;
  check references before moving anything (see AGENTS.md).

Local dev: `$env:PORT=5500; node Public/preview.js` → `http://127.0.0.1:5500/`.

## Data flow (spreadsheet → database → site)

1. **Rules spreadsheet** (one workbook, several tabs) is the non-coder
   control surface, synced by Admin "Update rules spreadsheet"
   (`Membersonly/pages/stats/import.js` →
   `admin_sync_community_rules`):
   - Rules tab: points values per competition, found **by section heading**
     anywhere on the sheet.
   - Titles tab: `rank, title, CP` rows → title catalogue.
   - Competitions tab: competition → points bucket (Lee / Abshot /
     Alverstoke / General / Dynamic). Wednesday Handicap is split by era:
     `<2022` → Alverstoke, `2022 and later` → General.
   - Competition sources tab (optional): one row per competition season
     (Competition, Season, Spreadsheet, Gid). When present it replaces the
     built-in `configuration.js` season list at stats-refresh time.
2. **Competition spreadsheets** (one workbook per competition, tab per
   season) are read by "Refresh competition stats"
   (`admin_import_community_points`). Every refresh deletes and re-inserts
   that data, so sheet changes (values *or buckets*) apply on the next
   refresh after a rules sync.
3. **LeagueMaster team results** are scraped by the `refresh-team-stats`
   Edge Function (Lee + Abshot, Main + Ladies). It is deployed by pasting
   `loginsystem/supabase/functions/refresh-team-stats/index.ts` in the
   Supabase dashboard; a copy lives in the old `leesquash` folder.
4. **Points engine** (`community_points_rebuild`, latest in migration 054):
   team points are rebuilt per club bucket from match rows; spreadsheet
   points carry the bucket stamped at import; titles/site points are
   General. Combined totals sum all buckets — buckets never change totals,
   only attribution. Every rebuild writes `stats_activity` rows.
   Per-result points (`community_points_for_result`, migration 064) are a
   generic weighted sum driven by `weighted_fields` descriptors in the
   saved rules for the five weighted competitions; Box Leagues keeps its
   bespoke branch and the old branches remain as fallback.
5. **Messages store**: a trigger syncs each activity into
   `community_progress_messages` (`community_progress_sync_activity`).
   Team imports create no message of their own since migration 055 — the
   points message carries the earning match (`team_matches`). The Stats
   overview, player feed and title announcements all read this store.
6. **Coach session spreadsheets** (Admin coach-session import): tabs become
   rows in `community_coach_sessions`, rendered as extra public tabs.
   Sources are listed in `coachSessionSources`
   (`Admin/coach-session-import.js`); each source needs its own Admin panel
   and tool grant scoped to its spreadsheet ID. Adding a coach is one
   registry entry plus a grant — the page template stays the standard
   session layout.

## Identity and clubs

- A player's key is their lowercased name today; `community_resolve_player_key`
  folds merged/variant keys. Merged-account fixes are a known deferred
  piece of work — discuss with Paul before touching identity. The agreed
  design (canonical registry extending the existing alias tables, driven
  by a Players spreadsheet tab plus the Admin merge tool) is in
  `docs/player-registry.md`. Stage 1 (migration 065) adds the registry
  tables (`community_players`, `community_player_source_ids`) seeded from
  existing data, with write-time canonicalisation by source ID → alias →
  registry name → provisional auto-register. Stage 2 (migration 067) syncs
  the Players tab via the rules button; the backfill is a later stage.
  Presence (migration 075): signed-in members heartbeat into
  `community_presence` every two minutes; profiles show an Online/Offline
  pill (15-minute window) beside the PLAYER PROFILE heading, and the
  header Friends drawer lists online friends first (migration 076;
  admins pinned first and virtually present in everyone's list without
  using a friend slot since 096) with 1:1 chat threads (their own `chat`
  stream since 092, polled every 5 seconds while the drawer is open)
  and level-8 group chats (086).
  Non-player accounts (migration 079): parents/helpers sign up with
  `account_kind` parent/helper and get a synthetic `member-<id>` player
  key, so points, levels, presence, groups and messaging all work without
  a playing profile; helper points are admin-awarded into `helper`
  competition rows. Guardian links can target a junior *player*
  (`junior_player_key`) with no junior account, filling in the account
  link when one appears; guardians can switch individual powers off for
  a junior (`community_guardian_power_controls`, enforced in
  `community_can_use`) — controls govern permission only, never content
  access.
- Clubs are rows in `public.clubs` (`lee`, `abshot`, `alverstoke`,
  `general`). `general` is a points bucket, not a joinable club, and never
  appears in club filters or the profile Clubs box.
- A player's **club tags** (profile Clubs box, overview and Teams club filters; Teams defaults to the viewer's tags, or Lee when they have none, with an All tab combining Main+Ladies) are
  derived, not stored: every club bucket in which they have scored points
  (`competition_stats.club_id`, points > 0). The overview RPC returns them
  per row as `player_clubs` (migration 063).
- Team points attribute to the club of the team actually played for
  ("Dynamic" on the Competitions sheet).

## Pages and sections

- Public sections/pages: `Public/config.js`. Members area reuses them and
  adds Stats/Members (`Membersonly/config.js`). Page content renderers are
  JS functions returning HTML strings; there is no CMS.
- Coach-session pages are the exception: spreadsheet tabs → DB rows →
  generated tabs in the Racketball section (`Public/coach-sessions.js`).

## Conventions

- Shared browser helpers live in `shared/`; stats-only helpers
  (`formatTeamMatch`) in `Membersonly/pages/stats/team-match.js`.
- Database functions are `security definer` with
  `revoke all … from public, anon, authenticated`, then grant to
  `authenticated`. Match that pattern in new migrations.
- New migrations continue the numbering; Paul runs them in the SQL Editor
  (copy also goes to the matching path under the old `leesquash` folder).
  Code that needs a migration must say so, and must degrade gracefully
  before it runs. `docs/function-index.md` lists the latest definition of
  every function/view — start there, not at migration 001.

## Legacy folders (inventory — do not delete yet)

Audit (December 2026): live apps (Public, Membersonly, Admin, loginsystem)
import almost nothing from the root legacy folders. The one exception is
`squash/scripts/configuration.js` (competition registry fallback). The
rest — `achievementdesign/` (10 files, also duplicated inside `squash/`),
`achievements/` (3), `competitions/` (9), `components/` (2), `css/` (1),
`data/` (3), `leaderboards/` (2), `profiles/` (12), `scripts/` (4),
`websitepoints/` (11), and most of `squash/` (63 files total) — is the
pre-rebuild site. GitHub Pages still serves these paths, so old links may
land there. Any cleanup is a separate, deliberate task: check for external
links first and redirect what matters, then remove. Until then, treat
them as read-only history.
- Verify every change: `node --check` on changed JS, exercise the page,
  wait for the GitHub Actions deploy to go green, one deploy at a time.

## Known ceilings (documented, not yet addressed)

- Adding a *new competition type* still needs code in several places:
  registry fallback, rules parser section, labels (`competition-points.js`,
  `stats.js`, `activity-feed.js`) and the Points page text. Its points
  formula needs no SQL if it is a weighted sum (add `weighted_fields` to
  the parser's rules); bespoke shapes (like Box Leagues' highest-box
  bonus) still need a SQL branch. Adding a *season* to an existing
  competition is a spreadsheet row (registry tab).
- Stats pages load whole views into the browser; fine at current volumes,
  revisit with server-side paging if row counts grow ~10×.
- The schema is defined by the 2026-12-14 baseline (migrations 001–064
  squashed; originals archived). The latest definition of each function
  wins — use `docs/function-index.md` instead of reconstructing the chain.
