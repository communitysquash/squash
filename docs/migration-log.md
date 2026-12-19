# Migration run log

The authoritative record of which migrations Paul has actually
run in the Supabase SQL Editor. Read this before ever asking
Paul to run a migration. Update it in the same turn that Paul
confirms a run or a probe verifies a function/column exists —
never leave a confirmed run only in chat memory.

Status key: **applied** = Paul confirmed, or verified by
probing the live database. **unconfirmed** = created and
asked, no confirmation found — ask/probe, don't assume.
Deleted/skipped numbers were never applied and never will be
(running them is an error).

| # | Status | Evidence / notes |
|---|--------|------------------|
| 145 | applied | Feed function exists (403 to signed-in users, service-role only) |
| 146 | applied | Team-move editing (pre-Dec-2026 session history) |
| 147 | deleted unapplied | Data fix done via website instead |
| 148 | applied | Group/SLTC team renames |
| 149 | applied | Same-team mirroring |
| 150 | deleted unapplied | Name fix done via scorecard Edit tool |
| 151 | applied | SLTC teams linked to groups (verified links + points) |
| 152 | applied | Paul confirmed; rules RPC probed returning create_group level 10 |
| 153 | deleted unapplied | Direct user-add; superseded by seeded-profile model (154) |
| 154 | applied | Seeding worked live (79 seeds inserted via its RPC) |
| 155 | never existed | Draft folded into amended 154 before running; not a real number |
| 156 | applied | Paul confirmed ("156 done") |
| 157 | applied | Paul confirmed; probed import reaching validation, not 42501 |
| 158 | applied | Paul confirmed ("done both" with rules update) |
| 159 | applied | Restore ran afterwards: 108 title rows regenerated, Tom Weston back to Level 21 |
| 160 | applied | Paul confirmed ("run"); message dedupe applied |
| 161 | deleted unapplied | Level-up dedupe at activity level — rejected approach, replaced by manual feed-delete tool (162) |
| 162 | applied | Paul confirmed ("Ran.") |
| 163 | applied | Paul confirmed ("163 ran") |
| 164 | deleted unapplied | Direct-add for claimed seeded players — superseded by 168 conversion model |
| 165 | applied | Probed: seeded-only Leo Sharp shows Abshooters on his profile groups |
| 166 | never existed | Number skipped |
| 167 | applied | Paul used founder tool (Mark Sharp owner of Abshooters, Jon Ramsey owner of Tin Men) |
| 168 | applied | Rerun attempt errored 42723 "already exists" on its sync function — proof an earlier complete run created it |
| 169 | applied | Probed: set-player-role and enter-with-profiles exist and validate; rerun trips on plain CREATE (proof of completion) |
| 170 | applied | Probed: recent logins returns ordered deduped list; player last-seen returns timestamps |
| 171 | applied | Paul confirmed queue looks good after running it |
| 172 | applied | Paul confirmed; probed entries list returns rows (4 for Sep 2026 stage) |
| 173 | applied | Paul confirmed ("173 run"); queue is now the sending source, pause blocks export |

Next new migration number: **174**.

Older migrations (001–144) were applied and verified during
Dec 2026 before this log existed (see AGENTS.md history);
134 and 087 never existed.
