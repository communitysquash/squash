# Working on The Squash Community website — read this first

This file is for any AI agent or developer picking up the site. It is the
single source of truth for how the project is organised and deployed.
**Do not guess the layout — follow this file.**

## For Paul (the site owner)

- Always work in the **`squash-repo`** folder on the Desktop
  (`C:\Users\Paul\Desktop\squash-repo`). That is the real GitHub repo.
  The older `leesquash` folder is only a backup — do not upload from it.
- To make a change, open that folder with your agent and say:
  *"Read AGENTS.md, make the change, test it, commit and push, and wait
  for the deploy to go green."*
- **Never upload whole folders through the GitHub website.** That caused
  the overlapping failed deploys in December 2026. Changes go through Git.
- After a push, check the repo's **Actions** tab: only start the next
  change once the run is green.
- Database changes are separate: when an agent adds a migration file,
  you run it once in the Supabase SQL Editor (in number order), then the
  agent commits and pushes the code.

## Agent instructions

### Repository layout

The git repo root is the website root. It is plain HTML/CSS/JS with
**no build step** — ES modules served as-is. Paths are case-sensitive
on GitHub Pages, so match folder/file case exactly (`Public`,
`Membersonly`, `Admin`, `loginsystem`).

- `index.html` — redirects to `Public/index.html`.
- `Public/` — public website (sections defined in `Public/config.js`;
  pages in `Public/pages/<section>/`; `Public/app.js` is the entry).
- `Membersonly/` — signed-in members area (entry `Membersonly/app.js`,
  sections in `Membersonly/config.js`, which reuses the public sections).
- `Admin/` — admin panel, only loaded inside the members area.
- `loginsystem/` — sign-in (`index.html`, `app.js`, `config.js` with the
  public publishable key only — **never commit a service-role key or any
  secret**), plus `supabase/migrations/` and `supabase/functions/`.
- `shared/` — dependency-free browser helpers shared by Public, Membersonly
  and Admin (`html.js`: escaping/links; `data.js`: paged view loader).
  Import from here instead of copy-pasting helpers into pages.
- `docs/architecture.md` — concise system map (data flow, buckets, identity,
  conventions). Read it after this file; keep both current.
- `squash/` and the loose legacy folders at the root
  (`achievements/`, `competitions/`, `scripts/`, etc.) — **do not
  delete, move or rename these**, even though they look duplicated.
  Live code still references them (e.g. `squash/scripts/configuration.js`)
  and old URLs may point at them. Cleanup is a separate, deliberate task.

### Running locally

From the repo root:

```powershell
$env:PORT = 5500
node Public/preview.js
```

Then open `http://127.0.0.1:5500/`. The preview server sends
`Cache-Control: no-store`, so a normal reload picks up changes;
hard-reload (Ctrl+F5) if something looks stale.

### Deploying (every change, every time)

1. `git status` — know exactly which files changed and why.
2. Run `node --check` on every changed `.js` file. Test in the browser.
3. Commit only the intended files with a clear message.
4. `git push`.
5. **Wait for the GitHub Actions "pages build and deployment" run to go
   green before making or pushing the next change.** Overlapping
   deploys cause the "Deployment failed, try again later" failures.
   If a run fails only at the deploy step, wait a few minutes and
   re-run it; pushing again straight away makes it worse.
6. Never force-push. Never commit `.temp/` folders, `.env` files, or
   test triggers like `DEPLOY.txt`. (A leftover `DEPLOY.txt` from
   December 2026 may still exist on GitHub — harmless; delete via
   github.dev if convenient.)

### Database migrations

- Migrations live in `loginsystem/supabase/migrations/`, numbered
  sequentially. Migrations `001`–`064` are squashed into the dated baseline
  (`000_baseline_2026-12-14_part1–4.sql`, **fresh databases only** — never
  run on production, which already has them applied); the originals are
  archived in `migrations/archive-001-064/` for reference. New migrations
  continue at `065`. Read the latest definitions (see
  `docs/function-index.md`) before adding a new migration; match their
  style (security-definer functions, `revoke all ... from public, anon,
  authenticated`, then grant to `authenticated`).
- **Never edit a migration that has already been applied.** Create a
  new numbered migration instead.
- **Do not squash applied migrations into a new baseline as a
  tidy-up.** The 001–064 baseline exists for fresh databases only;
  applied numbered files are the audit trail Paul runs from, and
  renumbering/replacing them desyncs repo from production. A
  future squash (e.g. 065–144) is a separate deliberate
  fresh-install project requiring a full fresh-database test
  first — not housekeeping. Editing/deleting a migration *before*
  Paul has applied it is fine (precedent: 134 deleted unapplied,
  skipped numbers like 087 are harmless).
- **Design RPCs to reduce follow-up migrations:** include likely
  variants in the first return (e.g. both today's and all-time peaks)
  so UI-only tweaks stay in code without a database change. Paul runs
  each migration by hand, so every avoidable one is real work for him.
- The agent creates the file; Paul runs it in the Supabase SQL Editor.
  For easy copy-paste, also copy each new migration (and any Edge
  Function files Paul must paste into the Supabase dashboard) into the
  matching path under the old `leesquash` folder — those copies are
  staging for Paul only; `squash-repo` remains the canonical version.
  Code that depends on a migration must not be pushed as if it were
  already applied — tell Paul to run it first.
- Current state (December 2026): migrations up to `064` are applied.
  Highlights: `048` messages store (`community_progress_messages`),
  `049` rebuild no longer records rank-only changes, `050` player feed
  from messages, `051` live Stats overview from messages, `052` coach
  session pages from spreadsheets, `053` scoped tool grants
  (`member_tool_grants`, `has_tool_grant()`), `054` club buckets for team
  points (Lee/Abshot), `055` team matches report only through the points
  change (match carried on the points message), `056`–`057` player feed
  team-match wording + backfill, `058` default titles for unlinked
  profiles, `059` spreadsheet competition buckets
  (Lee/Abshot/Alverstoke/General), `060` bucket on the stats view,
  `061` Wednesday Handicap pre-2022 = Alverstoke bucket, `062` overview
  event buckets, `063` overview rows carry the player's club tags,
  `064` generic weighted-fields points formula.
  Migrations `065`–`098` (applied by Paul through Dec 2026; `087` was
  skipped, never existed): player registry + Players-tab sync (065–067),
  groups/forums/SLTC entries (068–070, ownership transfer 069), messages
  + envelope (071–074), presence + friends drawer (075–078), parent/
  guardian accounts + power controls (079), editable welcome message
  (080–082), points/stats labels (083–084), title-unlock notices (085),
  level-8 group chats (086), per-person message deletion (088),
  duplicate-send guard (089) + ambiguity fix (090) + player-addressed
  delete fix (091), independent 1:1 chat (`kind='chat'`, drawer-only;
  092 + stray sweep 093), level badges (094), Your Titles page catalogue
  (095), admins virtually in everyone's friends list without using a
  friend slot (096), envelope counts message centre only (097), admin
  system message on each new registration (098), friend-added notice
  (099), group sender profile links (100), forum author profile links
  (101), message pinning (102), platform stats bar (103–105),
  points history from messages (106), per-title breakdown (107),
  points growth graph (108), group profile showcase (109–110),
  two-key group deletion (111), SLTC match-by-match scores +
  captain role + seeded Seasons 1–3 (112), forum latest-topic deep
  links (113), group logos + storage policies/grants + bucket cap
  (114–117), admin historic SLTC events/ad-hoc teams (118),
  standings grouping fix (119), unified results interface reads
  (120), events soonest-first + event editing + Season 3 dates
  25 Sep 2026 / 21 May 2027 (121), standings interpret entered
  scores over seeded rows (122), per-event scorecards RPC (123),
  scorecard editing RPCs (124), Season 3 date 24 Jul 2026 (125),
  per-entry player totals table + Week 1 (24 Jul 2026) seeded
  from the spreadsheet + Won/Lost tracking on future games (126),
  scorecard played-count fix (127), group history reads player
  totals (128) + placement cast fix (129), Compute Season (130),
  SLTC points switch-over (131), no score validity rules (133;
  134 was deleted before ever being applied — a skipped number
  like 087), opponent mirroring (135), scorecard player wins
  (136), mirror backfill (137), Independants spelling merge
  (138), won stored everywhere (139), canonical-row source of
  truth (140), mirror alias fix (141 superseded by identical
  142 after a stale paste), player_team on match lines (143),
  per-stage compute from Sep 2026 with pre-Sep stages archived
  untouched (144), SquashLevels feed support (145, created).
  Migration run state lives in docs/migration-log.md — read
  it before asking Paul to run anything, and update it when
  he confirms or a probe verifies. Verified through 172
  (Dec 2026) except 168 unconfirmed; next new migration
  is 173. Chat
  facts worth knowing:
  the drawer polls every 5s while open (drafts/cursor/scroll
  preserved); badges refresh in the background every 15s (`app.js`
  `startBadgeRefresh`) so indicators appear without a page reload
  once the tab has current code; GitHub Pages caches code ~10
  minutes, so after a deploy during testing one hard refresh may
  still lag once; the drawer resets to the main Friends view on
  open/expand. Paul is actively testing with invited testers from
  Dec 2026 — expect in-product feedback via the tester account
  chat/forum. SLTC recording lives on two Stats pages (hidden
  tabs, linked from Groups and the SLTC stats page): **Enter
  Results** is the capture tool (captains in the event window,
  admins any time; stage/team/player dropdowns over text boxes,
  six auto-advancing score boxes, selections persist), and
  **Scorecards** is the adjustment/display view (selector =
  Season 1, Season 2, then each date). From September 2026 the
  card design is new-style — team header, vertical player boxes
  (Played/Won/Games won/Points), then read-only raw match lines
  with an admin Edit button that inline-edits the scores; the
  first-entered match row is the source of truth and its mirror
  is DB-synced (140). Everything before September stays in the
  old archived format. **Compute this stage** (144, admin, per
  event from Sep 2026) writes only that stage's `sltc`
  competition_stats rows (marked stage_event_id) and recalculates
  CP; the whole-season compute (130/131) was dropped by 144 and
  must not be used to touch archived stages. The spreadsheet
  import no longer reads SLTC (`buildCompetitionImport` skips
  it; the import RPC preserves `sltc` rows) — old imported rows
  for Seasons 1–2 and July 2026 remain as history and keep
  awarding as before. Sep 2026+ canonical matches are also
  served to SquashLevels as a CSV results feed
  (`community_sltc_results_feed` + Edge Function
  `sltc-results-feed`, bearer token secret
  `SQUASHLEVELS_FEED_TOKEN` set by Paul in the dashboard;
  mirrors excluded via `mirror_of_id`, window filtered on
  `updated_at`). Dec 2026 bug hunts: all 61 live JS files
  syntax-clean, every called RPC defined, every page link
  resolves, main-page crawl error-free; stats pages load only
  their own competition's rows. `docs/function-index.md`
  regenerated (203 entries, baseline sections + migrations
  065–144).

### Access model

- `member_profiles.role` is `member` or `admin`. Only admins see every
  admin tool.
- Other members can hold **tool grants** (`member_tool_grants`:
  one tool, optionally scoped to one spreadsheet/section, e.g.
  `coach_sessions` scoped to Mark's spreadsheet ID). Granted members
  see only their tools in Admin, and database functions check the same
  grant. Grant/revoke via the buttons beside the tool's title in the
  Admin panel (full admins only).

### Known unfinished / deferred work

- **Member Points page** still uses the old `community_my_points_activity`
  reader — planned next step is moving it onto the messages store like
  the overview and player feed already were.
- **Merged player accounts** — a known tricky deferred issue. Player
  identity is based on the player name; do not attempt a fix without
  discussing it with Paul first.
- Old database readers (`community_recent_stats_activity`,
  `community_player_activity`, `admin_preview_*`) still exist in the
  database but the site no longer calls them. Leave them in place.

### Style of work

- Keep changes small, consistent with surrounding code, and low-risk.
  Do not break working pages to finish a feature.
- Paul is not a coder: summaries must be plain language, short, and
  focused on what changed and what he needs to do (usually: run a
  migration, click a button, check Actions is green). Do not drown him
  in detail.
- Paul's layout/positioning feedback describes the **desktop** layout.
  Always check mobile separately (true device-width rendering, e.g.
  CDP device emulation — plain headless screenshots crop) and adapt
  with media queries/stacking rather than forcing the desktop
  placement onto phones.
- Verify before claiming success: syntax-check changed files, view the
  page locally, and confirm the deploy is green.
