# Groups and Squash Levels Team Challenge entry — design

Status: **built (migration 068, December 2026), awaiting Paul running 068.**
Fixtures seeded: Fri 29 Jan 2027 and Fri 19 Mar 2027, 18:20 (Europe/London),
entries close at the event start ("on the night").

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
- **System messages** (migrations 071–072, 080): invites, applications, responses
  and role changes generate system messages in the Messages page (header
  envelope flashes red while unread), each linking back to Groups. Every
  new account also receives the same welcome system message at sign-up
  (migration 080), waiting unread in the inbox until first sign-in. The
  welcome text itself lives in `community_welcome_message` (migration 081)
  and is editable from Admin → Welcome message (blank switched off);
  members can delete their own messages from the Messages page (per-person
  deletion since migration 088 — deleting your copy never removes the
  other person's). Admins also get a system message on each new
  registration (098), and members when someone adds them as a friend
  (099). Inbox messages can be pinned to the top of the recipient's
  inbox (102, `recipient_pinned_at`; Pin button at the left of each
  inbox row).
- **1:1 chat is its own system** (migration 092): friends-drawer conversations
  use kind `chat` and never appear in the Messages page; chat unread signals
  are the drawer-header and Friends-button totals (hover labels break out
  direct vs group counts) plus a count on the Group chats tab — the envelope
  never counts chat (097). Formal PMs composed on the Messages page remain
  kind `private` in the message centre.
- **Group chats** (migration 086): WhatsApp-style multi-person threads in
  the Friends drawer (Friends / Group chats tabs). Creating one needs the
  `create_group_chat` power (level 8); anyone in the chat can add friends
  or post. Group-chat messages are stored in `community_messages` with
  kind `group_chat` and do not appear in the Messages inbox; the envelope
  excludes them (097). Sender names in group chats link to player
  profiles (100), as do forum author names (101).
  Members can also send private messages from the same page (Inbox/Sent
  folders); sending requires the `private_messages` power (level 6,
  migration 073), while receiving and system messages work at any level.
  Messages can also be addressed to a player with no account yet
  (migration 074): they wait unread and appear in the inbox as soon as
  that player is linked to a member account.
- Members-area **Groups page**: my groups, create form (only if the
  power checks out), invites inbox, group detail page with members list.

### Stage 2 — group forum

- `community_topics.group_id` (nullable; null = global forum as today).
- Group-scoped topic/post RPCs reusing the same tables and posting
  powers, gated on group membership. Global forum RPCs keep filtering
  `group_id is null`, so nothing changes there.
- The forum UI lives on the **Community page as tabs**: "Community"
  (everyone) plus one tab per group the signed-in user belongs to
  (`my_role` set; site admins see all group tabs). The group page itself
  links to the tab rather than hosting a second forum UI. Group admins
  can remove posts in their group; lock/sticky stay site moderators.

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

## Decisions (Paul, December 2026)

1. **Visibility**: listed inside the members area (not public outside it),
   each group with its own page; anyone linked can apply to join, and
   approval grants access to group-only pages (forum, entry).
2. **Roles**: the founder appoints group admins (`owner` / `admin` /
   `member`); group admins invite, approve applications, manage roles and
   members, and enter SLTC squads. Group admins are unrelated to site
   admin/moderator powers. Ownership transfer (migration 069): the owner
   (or a site admin) hands ownership to another member, who becomes
   owner while the previous owner drops to group admin.
3. **SLTC squad**: up to five, picked by a group admin at entry time.
4. **Entry**: group admins only; one entry per group per event, editable
   until the deadline.
5. **Deadline**: on the night — entries close when the event starts.
6. **Remaining fixtures this season**: 29 January and 19 March 2027.
7. **Recording (updated Dec 2026, migrations 112–144)**: the spreadsheet
   no longer records SLTC. Capture is the dedicated **Enter Results**
   page (captains for their own team in the event window, site admins
   any time; first entry creates the canonical match row, mirrored
   to the opponent's team). The **Scorecards** page is adjustment/
   display: everything before Sep 2026 is archived in the old format
   (totals only, best available); from Sep 2026 cards show team
   header → vertical player boxes (Played/Won/Games won/Points,
   derived) → read-only raw match lines with an admin-only inline
   Edit. **Compute this stage** (per event, Sep 2026 onwards only)
   writes that stage's `sltc` Community Points rows; archived stages
   and their imported rows are never recomputed (the whole-season
   compute was dropped in 144). The spreadsheet import skips SLTC
   and preserves its rows. From Sep 2026, canonical matches are
   also published to SquashLevels as a CSV results feed
   (migration 145 + `sltc-results-feed` Edge Function, `?days=`
   window on submitted/updated time) for SquashLevels to pull
   and update player levels automatically. Season 3 dates:
   24 Jul 2026, 25 Sep 2026,
   29 Jan 2027, 19 Mar 2027, 21 May 2027.
