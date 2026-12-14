# Player registry — design

Status: **stages 1–2 built (migrations 065–067, December 2026)** — registry
tables, seed, canonicalisation triggers, and the Players tab sync in the
rules button. Stage 3 (backfill) was reviewed December 2026 and needed
nothing: both review queries returned no rows, i.e. no alias key still
holds rows in `competition_stats`, `team_match_stats` or title awards —
the merge tool already rewrote those rows at merge time and refreshes
reinsert canonicalised rows. Nothing here changes points maths.

## The problem today

A player's key is their lowercased name (`playerKey = name.toLowerCase()`
in the spreadsheet import and the team scraper). The same person under
two spellings ("Jamie Sample" / "James Sample", a married-name change, a
typo in one sheet) becomes two players with split points, two profiles,
and no reliable way back.

Half the machinery already exists, built for the Admin merge tool:

- `community_player_aliases` — alias key → canonical key + display name.
- Triggers rewrite `player_key`/`player_name` on `competition_stats` and
  `team_match_stats` inserts/updates to the canonical values.
- `community_resolve_player_key()` folds aliases on reads (views, RPCs,
  summaries).
- Admin merge panel picks pairs from all known player keys.

What's missing: a canonical **registry** of players, aliases and
LeagueMaster IDs that (a) the rules spreadsheet can drive, (b) new names
register into automatically as provisional, and (c) the scraper/imports
resolve through consistently — including by LeagueMaster ID, not just name.

## The registry

Two tables (new migration, sequenced from 065):

- `community_players` — one row per real person:
  `player_key` (unique canonical slug, assigned by the registry — not
  necessarily derived from the display name, so two people can share a
  display name), `display_name` (the name shown everywhere),
  `provisional` (true until a human has confirmed the player exists in
  the Players tab or via a merge), timestamps.
  `player_key` is the internal person ID for **every** player, signed-in or
  not, and is mostly invisible (it appears in registry/merge contexts).
  It is not the sign-in `user_id`: that exists only for people with a
  member account, linked 1:1 via `member_profiles.player_key`.
  Seeded from every distinct resolved key already in the data, with the
  most common spelling as display name — except merged players, whose
  display name is the canonical name already stored on their alias rows
  (migration 066), regardless of spelling counts.
- `community_player_source_ids` — external identifiers:
  (`source_system` = `leaguemaster`, `club_id`, `source_player_id`) →
  `player_key`. Unique on (system, club, source_player_id).

`community_player_aliases` stays as the alias table (name → canonical),
now also written by the spreadsheet sync. The Admin merge tool keeps
working unchanged, writing the same tables.

Canonicalisation on write becomes, in order:

1. **LeagueMaster ID** (team rows): if (club, source_player_id) is
   registered, rewrite key + name to that player.
2. **Name alias**: if the lowercased name is a known alias, rewrite to
   its canonical key + registry display name.
3. **Registry name**: if the key is a registered player, rewrite the
   display name to the registry spelling (registry name wins).
4. **Provisional**: otherwise the row lands as-is and the key is added
   to `community_players` as provisional, ready for review. Nothing is
   auto-merged — similarity to an existing player is for a human to judge
   in the Admin merge panel or the sheet.

## The Players tab (rules spreadsheet)

Fetched by name (`Players`) during Update rules spreadsheet; absent tab
means no-op (today's behaviour). One row per known name or ID:

| Name | Canonical key | Canonical name | LeagueMaster club | LeagueMaster ID |
| --- | --- | --- | --- | --- |
| Jamie Sample | jamie sample | Jamie Sample | | |
| James Sample | jamie sample | Jamie Sample | | |
| Jamie Sample | jamie sample | Jamie Sample | abshot | 12345 |

- A row whose Name equals the Canonical name registers that player
  (display name = Canonical name; registry name always wins).
- Other rows are aliases: that spelling routes to the canonical player
  on future imports/scrapes.
- LeagueMaster ID rows bind that club's ID to the canonical player.
- Sync **upserts only** — removing a row from the sheet never deletes an
  alias or mapping (removals stay a deliberate Admin action).
- Validation (fail the sync with a clear message, change nothing):
  every alias's canonical key has a self row; one alias never points at
  two canonicals; one LeagueMaster ID never binds to two players;
  canonical spellings are consistent for the same key.

The sync applies via a new `admin_sync_player_registry` RPC (admin
only, same grant pattern as other syncs). The Admin merge tool writes
the same tables, so both routes coexist.

## Existing duplicates

Cleanup is by deciding, per duplicate pair, either:

- add alias rows to the Players tab (bulk, reviewable in the sheet), or
- use the existing Admin merge panel (one pair at a time).

The sheet is the durable record and the sync is one-way (sheet →
database): the Admin tool does **not** write back to the spreadsheet.
A merge done only in the tool takes effect immediately in the database
(existing rows are rewritten by the merge itself) but must then be
mirrored onto the Players tab — add the alias row, and make sure the
canonical player's self row carries the same display name the tool
chose — or a later sheet sync could overwrite the tool's spelling with
the sheet's older one. Prefer the sheet for planned cleanups (run the
rules sync, then the next stats/team refresh routes historical rows
through the canonicalisation triggers); use the tool for urgent one-offs
and mirror them into the sheet afterwards.

Merging rewrites stored rows through the canonicalisation triggers when
they are next touched; a one-off backfill in the build migration updates
existing `competition_stats`/`team_match_stats` rows to canonical
key + registry name so history combines immediately. Points totals per
person then combine; splits across two keys' totals disappear. This is
the only irreversible-feeling step, so it runs **after** Paul has
reviewed the proposed alias list (generated from the seeded registry).

## Two people, one name

Names are **not** identifiers — two different people can both be
"Jamie Sample", and today they would collide into one `player_key`
(lowercased name) and share points. Paul confirmed (December 2026)
there are currently no two players sharing a name in the data, so the
seed needs no splits; the handling below protects future imports. The
registry fixes this the way professional systems do:

- Each person gets a **unique canonical key** assigned by the registry
  (`sam-porter`, `sam-porter-2`, …). Display names may freely repeat;
  the key is never derived from the name alone for new registrations.
- Routing precedence when a result arrives:
  1. **LeagueMaster ID** (per club) — unique per person in that system,
     so team results are never ambiguous.
  2. **Scoped name alias** — an alias row may carry a context (club or
     competition), so "Jamie Sample" in the Lee context and the Abshot
     context can route to different people.
  3. **Unscoped name alias** — only applied when that name belongs to
     exactly one registered person; otherwise the row lands provisional
     and flagged for a human to route, rather than guessed.
- Signed-in members are anchored by their account (`user_id`), a further
  identity signal the merge tool can use.
- On screen, same-name players are told apart by context that already
  exists: club tags, teams, and profile history. Registry display names
  may also carry a distinguishing suffix if Paul wants one shown.
- **Splitting** already-conflated history is manual: rows are separable
  where context differs (club, team, season, LeagueMaster ID), and the
  Admin merge tooling would need a split counterpart. This is expected
  to be rare and is handled case by case, not automatically.

## Rollout stages

1. **Migration + seed** (065): registry tables, seed from existing data,
   upgraded canonicalisation triggers (source ID → alias → registry
   name → provisional auto-register). No behaviour change for correctly
   spelled names; display names become registry names on new rows.
2. **Players tab sync**: parser + `admin_sync_player_registry` +
   validation. Paul creates the tab (template provided), first sync
   seeds display names/aliases from the generated list.
3. **Backfill**: _reviewed December 2026 — not required._ Both review
   queries (alias keys still holding rows; alias/canonical season
   collisions) returned no rows: historical merges were already rewritten
   by the merge tool, and refreshes reinsert canonicalised rows. If a
   future alias leaves rows behind, apply it with a one-off migration
   after review, as designed here.
4. **Admin polish**: merge candidates exclude already-aliased keys and
   flag provisional players, so the review list is short.

## Open points to confirm during build

- LeagueMaster `source_player_id` scope: register per club (safe) even
  if IDs turn out to be global.
- Provisional players with zero points (one-off sheet typos) can be
  hidden by the existing tools; no special casing needed.
- Display-name enforcement on reads: new rows are rewritten by trigger;
  historical merged rows were already rewritten by the merge tool (the
  stage-3 review found no alias rows remaining). Unmerged players keep
  their sheet spelling until their registry display name is set, at
  which point new rows use it.
