# Club layering — design proposal (December 2026, not yet implemented)

Status: **proposal for Paul to approve**. Nothing in the code or database
implements this yet. Existing behaviour (Lee-only site) must not change
until each phase is explicitly approved.

## The idea in one paragraph

Add a **club layer on top of the whole site**. A club is an organisation
users join (at registration or later; one account can join several
clubs, and can freely leave or rejoin at any time). Selecting a club
narrows the experience to that club's stats, leaderboards, feeds and
sessions. Selecting **no club (the default)** shows everything
combined across all clubs. **Teams** live inside a club (e.g. Lee 4th
team, Abshot 1st team). **Groups** sit *outside* the club layer:
members create them for informal gatherings of friends, potentially
spanning clubs, and they may later tie into group tournaments such as
the Squash Levels Team Challenge. Lee becomes the first club; its
existing data simply becomes "the Lee club's data".

Points are attributed to a **bucket**: one bucket per club (`lee`,
`abshot`, ...), plus a **`general`** bucket for events that are
genuinely cross-club or open (county championships and similar).
Every result's Community Points land in exactly one bucket, so club
totals, the general total and the combined total always reconcile.

Mark coaches at Abshot and plays at both Lee and Abshot. His account is
a member of both clubs. His spreadsheet sessions stay **shared** for
now (testing phase; they may move to Abshot-only later).

## Why not separate websites per club?

One website with a club picker matches what Paul asked for ("user can
select a club and then it would change their experience"), keeps one
codebase and one database to maintain, and lets people who play at two
clubs switch between them. Separate per-club deployments would mean
N copies to update. The data model below supports the one-site design;
if a club ever needs its own site, it can still be exported later.

## Data model (new tables, existing tables gain a club tag)

New tables:

- `clubs` — `club_id` (slug, e.g. `lee`, `abshot`), display name,
  created by, timestamps. The reserved bucket `general` is *not* a
  club you can join; it exists only as a points scope (see below).
- `club_memberships` — `user_id + club_id`, role (`owner`, `coach`,
  `member`), `joined_at`, `left_at` (null while active). These are
  **account** memberships (which clubs a signed-in user belongs to,
  follows and can administer). Joining and leaving are
  **self-service at any time** — no approval needed. Leaving ends the
  interval: the club leaves the user's selector and current-member
  views, but their historic results and points buckets stay exactly
  as recorded. Rejoining starts a new interval. Account membership is
  **separate from player affiliation** (below): leaving a club as a
  user does not erase the player record they built there by playing.
- `competitions` — `competition_id`, display name, kind; and
  `competition_editions` — one row per season's running of a
  competition, with **`attribution_scope`**: exactly one bucket —
  a club id for club-internal events, or `general` for cross-club /
  open events (county championships and similar). Set by the organiser
  (Paul/an admin) when the edition is set up; never derived.
- `groups` — `group_id`, name, description, created by,
  `home_club_id` (optional — a group may originate from a club but is
  **not owned by the club layer** and can span clubs), visibility.
  Members are users directly, so friends from different clubs can be
  in the same group.
- `group_memberships` — `group_id + user_id`, role (`organiser`,
  `member`).
- `teams` — `team_id`, `club_id`, name, kind (league team / squad).
- `team_memberships` — `team_id + player link`, role
  (`captain`, `player`). Links to the player record **within that club**
  (see below), not directly to the login account.
- `club_player_links` — `club_id + player_key` (primary key),
  `user_id` (nullable, the member account linked to that record),
  `first_seen_at`, `last_seen_at`. One `player_key` can link to
  several clubs (Mark plays at Lee and Abshot under the same record),
  and one member account can link several keys (spelling variants /
  merged records). **Affiliation is derived from playing, not joined
  manually:** a link is created automatically the first time a player
  appears for a club — a team match for a club team, or a result in a
  club-internal competition — and `last_seen_at` updates as they keep
  playing. It is never removed when someone stops playing; it is the
  historical fact that they played for that club. Lee's existing
  records use today's name-based `player_key` values unchanged;
  `member_profiles.player_key` remains the account's default (Lee) link.

Existing tables — careful: **results do not get a single `club_id`**
(see "Competitions linked to multiple clubs" below):

- `competition_stats` stays one row per player per competition edition
  (no club column — a result belongs to the event, not to a club).
- `player_summaries` (global) is replaced by per-club summaries keyed
  `(club_id, player_key)`; ranks are computed **per club**. The
  combined all-clubs ranking is computed by summing a person's linked
  records across clubs, counting each result once.
- `stats_activity` / `community_progress_messages` likewise carry no
  single club: a message's club visibility is worked out from the
  competition links and player links below (stored once, shown in
  every entitled club's feed).
- Team match tables are club-scoped through their team (phase 4).
- `community_coach_sessions.club_id` is **nullable**: `null` means
  shared — shown in every club view (Mark's sessions stay shared for
  now). A future move to Abshot-only would set his spreadsheet's club.
- Titles/Community Points stay Lee-wide in the first instance
  (`club_id = 'lee'`); per-club titles can come later if ever wanted.

Coach spreadsheets are registered in a small `coach_spreadsheets` table
(spreadsheet id, club or null-for-shared, label). The sync button for a
spreadsheet saves sessions under that spreadsheet's club (Mark's stays
shared for now). The existing tool-grant system still applies: a club
coach needs the `coach_sessions` grant scoped to their spreadsheet
(or the club membership role `coach` — one or the other, decided in
phase 1) to run the sync.

## User experience

- **Registration:** new members tick any clubs they want to join
  (several allowed, or none). Joining more clubs later happens from
  the club selector / profile.
- **Free join/leave (accounts):** members can join or leave any club
  at any time, self-service, no approval. Leaving removes the club
  from their selector; historic results, badges (affiliation at the
  time of the event) and points buckets are unchanged. Rejoining
  resumes membership. Tool grants (e.g. a coach's sync permission) are
  separate and are unaffected by leaving a club.
- **Player affiliation is automatic:** when the team scraper (or a
  club import) first records a player appearing for a club, it creates
  that player's profile in that club's context and links them to the
  club — no account needed. Their points from that club's teams/events
  attach to that club's profile and bucket. If the same person later
  plays for another club, a link (and profile context) appears there
  too, under the same or a variant key claimed by their account.
  Affiliation is never manually joined/left; it simply starts when
  they play and keeps updating while they do.
- **Profiles are viewed within a scope:** a profile opened from Lee
  standings shows the Lee record and Lee-attributed points; from
  Abshot standings, the Abshot record and points; the All clubs
  profile combines all buckets for the person with club badges.
- **Club selector** in the members-area header (and on the public site
  for browsing): **All clubs** is the default and means "everything
  combined"; selecting a joined club narrows the whole site to that
  club. Signed-out visitors default to All clubs. The choice is stored
  as the member's preference plus a per-device browser preference.
- **All-clubs (combined) view:** feeds show every club's messages,
  each tagged with its club; totals/leaderboards combine a person's
  linked records across clubs (via `club_player_links`). Selecting one
  club shows only that club's data and ranks within it.
- Selecting a club switches: Stats overview, leaderboards, competition
  pages, player profiles/feeds (that club's record for the person),
  and club-specific coach-session tabs (shared sessions always show).
- Public static pages (About, etc.) stay shared/community content in
  phase 1; club-specific landing pages can come later.
- **Groups**: any member can create a group, outside the club layer;
  friends from different clubs can join. A group page shows its
  members and a feed of those members' messages (reusing the messages
  store — no new feed machinery). A group may later be entered into a
  group tournament such as the Squash Levels Team Challenge, so groups
  are kept as a separate layer from clubs from the start.
- **Teams**: inside a club (Lee 4th, Abshot 1st, ...); roster pages
  inside the active club, building on the existing team stats once
  those are club-scoped (phase 2).

## Competitions linked to multiple clubs

Paul's events (Wednesday Handicap, SLTC, Generation Cup, ...) are not
single-club competitions: players from several clubs take part in the
same edition, with one shared standings table. The database must keep
three ideas separate that a single `club_id` column would muddle:

1. **The event itself** — a competition (e.g. Wednesday Handicap) run
   in editions by season. Result rows belong to the edition.
2. **Entitled clubs** — which clubs the competition is linked to.
   `competition_clubs (competition_id, club_id)` is many-to-many:
   Wednesday Handicap linked to Lee + Abshot + Nuffield means members
   of those clubs see the handicap in their club view. A brand-new
   club with no links sees none of these competitions in its own view
   (it still sees them in All clubs).
3. **Player affiliations** — `club_player_links`: which clubs each
   player record belongs to, and which member account it is.

How views are then worked out (stored once, shown in many places):

- **Standings for an edition** show *everyone* who played in it, in
  every entitled club's view, with each player's club(s) shown as
  **badges** next to their name. Filters on standings tables:
  **Everyone**, **My club**, **My clubs** (the union, for dual
  members), or a specific club. Filtering changes which rows are
  listed; the points shown are the event score either way.
- **Points attribution (exactly one bucket per result):** each
  edition's `attribution_scope` decides the bucket — a club id for
  club-internal events, or `general` for cross-club/open events.
  Team results attribute to the club of the team the player was
  actually playing for. So points buckets are `lee`, `abshot`, ...,
  plus `general`, and per-bucket totals always add up to the combined
  total. Example: Mark earns 1,000 with Lee, 1,000 with Abshot and
  500 in open county events. The Abshot ranking shows 1,000.
  General points don't inflate any single club's ranking; they have
  their own General ranking, open to everyone who played in those
  events.
  (This replaces earlier drafts: counting shared-event points in both
  clubs, and host-club attribution for individual competitions.)
- **A club leaderboard** ranks that club's linked players by their
  **attributed** points in competitions linked to that club. Visitors
  from other clubs appear in the standings but not in this club's
  ranking. The **General leaderboard** ranks everyone by points from
  general-bucket events.
- **Combined (All clubs) ranking** sums each person's attributed
  buckets across clubs, counting every result once.
- **Every table labels its points basis** in the UI ("Abshot points",
  "Combined points", the competition's own points), because some
  tables legitimately need combined scores while club rankings need
  attributed scores.
- **Rebuild maths:** when points are recalculated, a result's points
  for player K in competition C add to exactly one club summary —
  the attribution club above — and once to K's combined total. Ranks
  are then computed per club (and once combined).
- **Feeds/messages:** a points message is visible in a club's feed
  when its competition is linked to that club and its player is
  linked to that club. Stored once; visibility is computed from the
  two link tables, so linking a new club to a competition (or a player
  joining a club) updates what they see without copying rows.
- **Separate editions later:** if another club ever runs its *own*
  Wednesday Handicap from its own spreadsheet, that becomes a second
  edition (`competition_editions`: competition, season, host club)
  with its own results — the model already allows it by keying results
  to edition rather than to club.

Seeding: every existing competition is linked to Lee only, and every
existing player record is linked to Lee, so Phase 2 changes nothing
visible for Lee users.

## Phased rollout (each phase shippable on its own)

### Phase 1 — Teams first (clean first step)

Team results for other clubs are obtainable now (shared league data),
unlike individual competition spreadsheets, so teams come first:

- `clubs` + `club_memberships` tables; seed Lee and the other league
  clubs; Mark is a member of both Lee and Abshot.
- Registration lets new members tick clubs to join (multiple or none),
  and members can freely join/leave clubs afterwards (intervals on
  `club_memberships`; leaving never rewrites history).
- Club selector UI: **All clubs** by default, then each joined club.
- `teams` inside each club (Lee 4th, Abshot 1st, ...), seeded from
  the league; team results/imports carry their team's club, and team
  points attribute to that club.
- **Scraper expansion:** the LeagueMaster team scraper (currently
  hardcoded to Lee, clubid=4) is parameterised per club. Scraping
  another club creates player records for its players automatically
  and links each player to that club on first appearance — their
  points attach to their profile *in that club*. No accounts needed
  for those players to exist as profiles.
- Team standings/results pages get club **badges** and filters:
  Everyone / My club / My clubs / a specific club. Dual members can
  filter to their two clubs together.
- `community_coach_sessions.club_id` (nullable = shared); Mark's
  spreadsheet stays shared, so **no visible change** to his sessions.
- Admin: create clubs and club memberships (reuse the Grant/Revoke
  header-button pattern per club panel, full admins only).

### Phase 2 — Competitions and individual stats per club

- Add the `competitions` registry and `competition_clubs` links
  (seeded: every existing competition linked to Lee only).
- Seed `club_player_links` from existing player records (Lee).
- Points rebuild calculates per-bucket summaries using each edition's
  attribution scope (host club rule removed — the edition's bucket is
  set explicitly when it is created);
  combined totals count each result once. Imports take a competition
  (Lee remains the default, so existing flows do not change); a
  competition's club links decide who sees it.
- Overview / leaderboard / competition pages / player feed functions
  take a club filter (Everyone / My club / My clubs / specific club)
  and are called with the active selection.
- A new club starts empty until it is linked to competitions and its
  own spreadsheet import is set up.

### Phase 3 — Groups (independent of clubs)

- Any member can create/join a group; members are users, so groups can
  span clubs. Group pages reuse the messages store filtered by member.
- Later: a group can be entered into the Squash Levels Team Challenge
  as a tournament team — the group layer is designed for that from the
  start, but the tie-in itself is a later step.

## Decisions made (Paul, December 2026 brainstorming)

1. **Registration club choice:** users can tick one or more clubs to
   join when they register; dual (multiple) membership is allowed.
2. **No club selected = all clubs combined:** the default view shows
   stats for all clubs together; selecting one club narrows to it.
3. **Mark's sessions stay shared for now** (testing); they may move to
   Abshot-only later.
4. **One person, several clubs:** Mark (and anyone else) can be a
   member of Lee and Abshot at once, with a player record in each.
5. **Groups stay separate from clubs:** member-created, cross-club,
   informal — potentially tied into the Squash Levels Team Challenge
   later. **Teams are inside a club** (Lee 4th, Abshot 1st, ...).
6. **Cross-club events have their own bucket:** points buckets are
   per-club (`lee`, `abshot`, ...) plus `general` for open/multi-club
   events (county championships and similar), enabling generic
   tournaments. Each edition's bucket is set explicitly when created.
7. **Free join/leave:** players can join or leave a club at any time;
   historic results and attributed points stay as recorded.

## Open questions for later

- Combined ("All clubs") leaderboards sum points across clubs. That is
  fine while everyone uses the same Community Points formula; if a
  club ever scores differently, combined totals may need to stay
  club-tagged sections instead of a single summed ranking.
- Signed-out visitors: All clubs only, or may they pick a specific
  public club to browse? (Sessions/stats are already public reads.)
- Exact Squash Levels Team Challenge tie-in for groups (phase 3+).
- **Historic visibility:** badges and affiliation use the
  participation intervals on `club_player_links` (first/last seen
  playing for that club), so a player who starts playing for Abshot
  today does not retroactively acquire Abshot badges on last season's
  Lee results — affiliations grow as they actually play. (Confirm
  this is wanted.)
