# Groups and Squash Levels Team Challenge entry — design

Status: **proposed (December 2026), awaiting Paul's decisions below.**
First fixture to support: **Friday 29 January** (SLTC, 18:20–21:00,
teams of up to five, £5 members / £8.75 non-members at the venue).

## What exists today

- **Powers**: `community_progression_rules` (`ability_id`,
  `minimum_level`, `is_live`), enforced by `community_can_use(ability)`
  (linked player + level + live; admins always). The Points page lists
  them from this table.
- **Forum**: `community_topics` / `community_posts` — one global forum,
  posting powers (`create_topic`, `reply_to_topic`, `edit_own_post`).
- **Friends**: requests between linked players (`community_friends`),
  the pattern group invitations should follow.
- **SLTC**: public page + stats import from a spreadsheet whose rows carry
  a team name. Entries are currently organised off-website.

## Proposed build

### Stage 1 — power and groups core

- New power `create_group` at **level 10**, live.
- `community_groups` (name, description, created_by, timestamps) and
  `community_group_members` (group, user, role `owner`/`member`,
  joined_at), plus `community_group_invites` (group, invitee, invited_by,
  status pending/accepted/declined, timestamps).
- RPCs (admin/owner-checked inside, standard grant pattern):
  create group (requires `community_can_use('create_group')`),
  invite member, respond to invite, leave group, list my groups,
  list group members, remove member (owner/admin).
- Members-area **Groups page**: my groups, create form (only if the
  power checks out), invites inbox, group detail page with members list.

### Stage 2 — group forum

- `community_topics.group_id` (nullable; null = global forum as today).
- Group-scoped topic/post RPCs reusing the same tables and posting
  powers, gated on group membership. Global forum RPCs keep filtering
  `group_id is null`, so nothing changes there.

### Stage 3 — SLTC entry

- `community_sltc_events` (date, title, entry_deadline, notes), seeded
  with the 29 January fixture; future fixtures are rows (Admin-editable
  later if wanted).
- `community_sltc_entries` (event, group, entered_by, squad player keys,
  entered_at; one entry per group per event).
- Entry UI on the group page: pick the squad (from group members),
  confirm, submit. Organiser view: Admin panel list of entries per event
  (team, captain, squad) — the digital replacement for the spreadsheet
  entry list. Payment stays at the venue as today.

## Decisions needed from Paul

1. **Visibility**: private invite-only groups, or listed/discoverable
   groups people can ask to join?
2. **Invites**: sent by group owner/admins only, or any member?
3. **SLTC squad**: exact size for entry (public page says "up to five"),
   and does the captain pick the squad at entry time (groups may have
   more than five members socially)?
4. **Entry deadline**: when does entry for a fixture close?
5. **Who can enter**: group owner only, or any group member?
