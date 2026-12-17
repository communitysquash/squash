import { escapeHtml, initials } from "../../../shared/html.js";
import { levelBadgeHtml } from "../../elements/friends-drawer.js";
import {
  connectSltcEnterResultsControls,
  renderSltcEnterResultsPage,
} from "../stats/stats.js";
import { getAvatarUrl } from "./avatars.js";

let activeGroupId = null;
let activeGroupProfileId = null;
let groupSeedSelectedId = null;
let groupProfileTab = "overview";
let groupEntered = false;
let currentGroupLogoPath = null;
let currentGroupName = null;
let savedBrandHtml = null;

export function getGroupEntered() {
  return groupEntered;
}

async function applyGroupBrand(supabase) {
  const titleEl = document.querySelector("#site-title");
  const headerEl = document.querySelector(".site-header");
  if (!titleEl || !headerEl) return;
  const entered = Boolean(groupEntered && activeGroupProfileId);
  headerEl.classList.toggle("group-entered", entered);
  const mark = titleEl.querySelector(".brand-mark");
  if (!mark) return;
  if (savedBrandHtml === null) savedBrandHtml = titleEl.innerHTML;
  if (!entered) {
    if (titleEl.dataset.groupBrand === "1") {
      titleEl.innerHTML = savedBrandHtml;
      delete titleEl.dataset.groupBrand;
    }
    return;
  }
  if (currentGroupLogoPath) {
    const url = await getAvatarUrl(supabase, currentGroupLogoPath);
    if (url) {
      mark.innerHTML = `<img class="group-brand-logo" src="${escapeHtml(url)}" alt="" />`;
      const strong = titleEl.querySelector(".brand-wordmark strong");
      if (strong) strong.textContent = currentGroupName || strong.textContent;
      titleEl.dataset.groupBrand = "1";
      return;
    }
  }
  if (titleEl.dataset.groupBrand === "1") {
    titleEl.innerHTML = savedBrandHtml;
    delete titleEl.dataset.groupBrand;
  }
}

export async function resetGroupEntered(supabase) {
  groupEntered = false;
  await applyGroupBrand(supabase);
}

export function getActiveGroupProfileId() {
  return activeGroupProfileId;
}

export function setActiveGroupProfile(groupId) {
  activeGroupProfileId = groupId || null;
  if (groupId) {
    activeGroupId = groupId;
    groupProfileTab = "overview";
    groupEntered = false;
  }
}

function formatSltcGameScores(games) {
  return (games || []).map((game) => `${game.player}-${game.opponent}`).join(", ");
}

function formatDate(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleDateString([], { dateStyle: "medium" });
}

function formatStageDate(value) {
  return new Intl.DateTimeFormat("en-GB", {
    day: "2-digit",
    month: "2-digit",
    year: "2-digit",
    timeZone: "Europe/London",
  }).format(new Date(value));
}

function formatDateTime(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
}

function dateTimeLocalValue(value) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "";
  const pad = (part) => String(part).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

async function rpcData(supabase, fn, args = {}) {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw error;
  return data;
}

function groupsErrorPanel(error) {
  console.error("Groups load failed:", error?.message || error);
  return `
    <section class="member-panel">
      <h2>Groups</h2>
      <p class="member-error">Groups could not be loaded. Please check that migration 068 has been applied, then try again.</p>
    </section>
  `;
}

function requestStatusLabel(request) {
  if (request.kind === "invite") {
    return request.status === "pending"
      ? "Invitation pending your reply"
      : `Invitation ${request.status}`;
  }
  return request.status === "pending"
    ? "Application pending approval"
    : `Application ${request.status}`;
}

function computeGroupHighScores(groups, standings) {
  const groupsByName = new Map(
    (groups || []).map((group) => [group.name.trim().toLowerCase(), group]),
  );
  const groupTotals = new Map();
  const groupSquadNamesById = new Map();
  const historicalTotals = new Map();
  for (const row of standings || []) {
    const squadNames = [
      ...(row.squad_points || []).map((player) => player.name),
      ...(row.squad_names || []),
    ].join(" ");
    const linkedGroup =
      (row.group_id
        ? (groups || []).find((group) => group.group_id === row.group_id)
        : null) || groupsByName.get(row.team_name.trim().toLowerCase());
    if (linkedGroup) {
      groupTotals.set(
        linkedGroup.group_id,
        (groupTotals.get(linkedGroup.group_id) || 0) +
          Number(row.points || 0),
      );
      if (squadNames) {
        groupSquadNamesById.set(
          linkedGroup.group_id,
          `${groupSquadNamesById.get(linkedGroup.group_id) || ""} ${squadNames}`.trim(),
        );
      }
      continue;
    }
    const historicalKey = row.team_name.trim().toLowerCase();
    if (!historicalTotals.has(historicalKey)) {
      historicalTotals.set(historicalKey, {
        name: row.team_name,
        points: 0,
        memberText: "",
      });
    }
    const historical = historicalTotals.get(historicalKey);
    historical.points += Number(row.points || 0);
    if (squadNames) {
      historical.memberText = `${historical.memberText} ${squadNames}`.trim();
    }
  }
  const entries = [
    ...(groups || []).map((group) => ({
      group,
      points: groupTotals.get(group.group_id) || 0,
    })),
    ...[...historicalTotals.values()].map((historical) => ({
      group: null,
      historicalName: historical.name,
      memberText: historical.memberText,
      points: historical.points,
    })),
  ].sort((a, b) => {
    if (b.points !== a.points) return b.points - a.points;
    return (a.group?.name || a.historicalName || "").localeCompare(
      b.group?.name || b.historicalName || "",
    );
  });
  for (const entry of entries) {
    entry.rank =
      1 + entries.filter((other) => other.points > entry.points).length;
  }
  return { entries, groupSquadNamesById };
}

export async function renderGroupProfilePage(supabase, profile) {
  const groupRows = await rpcData(supabase, "community_get_group", {
    target_group_id: activeGroupId,
  });
  const group = groupRows?.[0];
  if (!group) {
    activeGroupId = null;
    activeGroupProfileId = null;
    groupEntered = false;
    await applyGroupBrand(supabase);
    return renderGroupsList(supabase, profile);
  }

  currentGroupLogoPath = group.logo_path || null;
  currentGroupName = group.name;
  const logoUrl = currentGroupLogoPath
    ? await getAvatarUrl(supabase, currentGroupLogoPath)
    : null;
  void applyGroupBrand(supabase);

  const canEditLogo =
    group.my_role === "owner" ||
    group.my_role === "admin" ||
    profile?.role === "admin";
  let storedLogoThumbs = [];
  if (canEditLogo) {
    try {
      const { data: storedFiles } = await supabase.storage
        .from("community-avatars")
        .list(`groups/${group.group_id}`, {
          limit: 50,
          sortBy: { column: "created_at", order: "desc" },
        });
      const storedPaths = (storedFiles || [])
        .filter((file) => file.id && file.name)
        .slice(0, 12)
        .map((file) => `groups/${group.group_id}/${file.name}`);
      storedLogoThumbs = await Promise.all(
        storedPaths.map(async (path) => ({
          path,
          url: await getAvatarUrl(supabase, path),
        })),
      );
    } catch {
      storedLogoThumbs = [];
    }
  }

  const isGroupAdmin = ["owner", "admin"].includes(group.my_role) || profile?.role === "admin";
  const isMember = Boolean(group.my_role) || profile?.role === "admin";

  const [members, pendingRequests, myRequests, friends, events, profileStats, sltcHistory, shouts, feed, canShout, standingsRows, allGroups, seedPlayersRows, scorecardRows] =
    await Promise.all([
      rpcData(supabase, "community_list_group_members", {
        target_group_id: activeGroupId,
      }).catch(() => []),
      isGroupAdmin
        ? rpcData(supabase, "community_list_group_requests", {
            target_group_id: activeGroupId,
          }).catch(() => [])
        : Promise.resolve([]),
      rpcData(supabase, "community_my_group_requests").catch(() => []),
      supabase.rpc("community_list_friends").then(({ data }) => data?.friends || []).catch(() => []),
      isMember
        ? rpcData(supabase, "community_list_sltc_events").catch(() => [])
        : Promise.resolve([]),
      rpcData(supabase, "community_group_profile_stats", {
        target_group_id: activeGroupId,
      }).catch(() => null),
      rpcData(supabase, "community_group_sltc_history", {
        target_group_id: activeGroupId,
      }).catch(() => []),
      rpcData(supabase, "community_list_group_shouts", {
        target_group_id: activeGroupId,
        limit_count: 50,
      }).catch(() => []),
      rpcData(supabase, "community_group_feed", {
        target_group_id: activeGroupId,
        limit_count: 50,
      }).catch(() => []),
      supabase
        .rpc("community_can_use", { ability: "leave_profile_shout" })
        .then(({ data }) => data === true)
        .catch(() => false),
      rpcData(supabase, "community_sltc_team_standings").catch(() => []),
      rpcData(supabase, "community_list_groups").catch(() => []),
      rpcData(supabase, "community_list_group_seed_players").catch(() => []),
      rpcData(supabase, "community_sltc_scorecards").catch(() => []),
    ]);

  events.sort(
    (a, b) => new Date(a.starts_at) - new Date(b.starts_at),
  );

  const allGroupsForAdmin = profile?.role === "admin" ? allGroups : [];
  const adminGroupOptions = (allGroupsForAdmin || [])
    .map(
      (adminGroup) =>
        `<option value="${escapeHtml(adminGroup.group_id)}">${escapeHtml(adminGroup.name)}</option>`,
    )
    .join("");

  const upcomingEvents = events
    .filter((event) => new Date(event.entry_deadline) >= new Date())
    .sort((a, b) => new Date(a.starts_at) - new Date(b.starts_at));
  const entriesByEvent = {};
  if (isGroupAdmin) {
    await Promise.all(
      upcomingEvents.map(async (event) => {
        try {
          const rows = await rpcData(supabase, "community_list_sltc_entries", {
            target_event_id: event.event_id,
          });
          entriesByEvent[event.event_id] = rows.find(
            (row) => row.group_id === activeGroupId,
          );
        } catch {
          entriesByEvent[event.event_id] = null;
        }
      }),
    );
  }

  const stats = profileStats?.[0] || null;
  const friendIdSet = new Set(
    (friends || []).map((friend) => friend.friend_user_id).filter(Boolean),
  );
  const friendMemberCount = members.filter((member) =>
    friendIdSet.has(member.user_id),
  ).length;
  const founderMember = members.find((member) => member.role === "owner");
  const groupAgeDays = Math.max(
    0,
    Math.floor(
      (Date.now() - new Date(group.created_at).getTime()) / 864e5,
    ),
  );
  const nextSltcEvent = upcomingEvents[0] || null;
  const facepileMembers = members.slice(0, 8);
  const onlineMemberCount = members.filter((member) => member.is_online).length;
  const newestMember = members.reduce(
    (newest, member) =>
      !newest || new Date(member.joined_at) > new Date(newest.joined_at)
        ? member
        : newest,
    null,
  );
  const pastSltcHistory = (sltcHistory || [])
    .filter(
      (entry) =>
        entry.event_id == null || new Date(entry.entry_deadline) < new Date(),
    )
    .sort((a, b) => {
      const aTime = a.starts_at ? new Date(a.starts_at).getTime() : null;
      const bTime = b.starts_at ? new Date(b.starts_at).getTime() : null;
      if (aTime == null && bTime == null) {
        return String(a.title || "").localeCompare(String(b.title || ""));
      }
      if (aTime == null) return 1;
      if (bTime == null) return -1;
      return aTime - bTime;
    });
  const ordinalPosition = (position) => {
    const suffixes = ["th", "st", "nd", "rd"];
    const remainder = Number(position) % 100;
    return `${position}${suffixes[(remainder - 20) % 10] || suffixes[remainder] || suffixes[0]}`;
  };
  const sltcSeasonResults = (standingsRows || [])
    .filter(
      (row) =>
        row.group_id === group.group_id ||
        row.team_name.trim().toLowerCase() ===
          group.name.trim().toLowerCase(),
    )
    .sort((a, b) =>
      String(a.season).localeCompare(String(b.season), undefined, {
        numeric: true,
      }),
    );
  const sltcTotalPoints = sltcSeasonResults.reduce(
    (total, row) => total + Number(row.points || 0),
    0,
  );
  const sltcBestPlacement = sltcSeasonResults.reduce(
    (best, row) =>
      row.placement != null
        ? Math.min(best ?? row.placement, row.placement)
        : best,
    null,
  );
  const sltcWins = sltcSeasonResults.filter(
    (row) => row.placement === 1,
  ).length;

  const myPending = myRequests.filter(
    (request) =>
      request.group_id === activeGroupId && request.status === "pending",
  );
  const memberIds = new Set(members.map((member) => member.user_id));
  const invitableFriends = friends.filter(
    (friend) =>
      friend.friend_user_id &&
      friend.profile_available &&
      !memberIds.has(friend.friend_user_id),
  );

  const roleLabel = (role) =>
    role === "owner"
      ? "Owner"
      : role === "admin"
        ? "Group admin"
        : role === "captain"
          ? "Captain"
          : "Member";

  const memberRow = (member, controls) => `
        <li${member.is_online ? ` class="is-online"` : ""}>
          <span class="friends-presence-dot" aria-hidden="true"></span>
          <span>${member.share_stats && member.player_key ? `<button type="button" class="group-member-link" data-player-profile-key="${escapeHtml(member.player_key)}">${escapeHtml(member.display_name || "Member")}</button>` : `<strong>${escapeHtml(member.display_name || "Member")}</strong>`}
          <small>${escapeHtml(roleLabel(member.role))} · Level ${escapeHtml(member.level ?? 1)}${member.rank ? ` · Rank #${escapeHtml(member.rank)}` : ""}${Number(member.total_points) > 0 ? ` · ${escapeHtml(Number(member.total_points).toLocaleString())} CP` : ""} · Joined ${escapeHtml(formatDate(member.joined_at))}</small></span>
          ${levelBadgeHtml(member.level)}
          ${controls && group.my_role === "owner" && member.role !== "owner" ? `
            <span class="group-member-actions">
              <select data-member-role-select="${escapeHtml(member.user_id)}" aria-label="Role for ${escapeHtml(member.display_name || "member")}">
                <option value="member" ${member.role === "member" ? "selected" : ""}>Member</option>
                <option value="captain" ${member.role === "captain" ? "selected" : ""}>Captain</option>
                <option value="admin" ${member.role === "admin" ? "selected" : ""}>Group admin</option>
              </select>
              <button type="button" class="button button-outline" data-member-remove="${escapeHtml(member.user_id)}">Remove</button>
              <button type="button" class="button button-outline" data-member-transfer="${escapeHtml(member.user_id)}">Make owner</button>
            </span>` : ""}
        </li>`;
  const directPlayerKeys = new Set(
    members
      .map((member) => (member.player_key || "").trim().toLowerCase())
      .filter(Boolean),
  );
  const seededMembersHtml = (seedPlayersRows || [])
    .filter((seeded) => seeded.group_id === activeGroupId)
    .filter(
      (seeded) =>
        !(
          seeded.claimed_user_id &&
          memberIds.has(seeded.claimed_user_id)
        ) &&
        !directPlayerKeys.has((seeded.player_key || "").trim().toLowerCase()),
    )
    .map(
      (seeded) => `
        <li>
          <span>${seeded.claimed_user_id && seeded.player_key ? `<button type="button" class="group-member-link" data-player-profile-key="${escapeHtml(seeded.player_key)}">${escapeHtml(seeded.display_name || seeded.player_key)}</button>` : `<strong>${escapeHtml(seeded.display_name || seeded.player_key)}</strong>`}
          <small>${seeded.claimed_user_id ? "Member" : "Player profile · not claimed yet"}</small></span>
        </li>`,
    )
    .join("");
  const membersHtml =
    members.map((member) => memberRow(member, false)).join("") +
    seededMembersHtml;
  const manageMembersHtml = members
    .map((member) => memberRow(member, true))
    .join("");

  const requestsHtml = pendingRequests.length
    ? pendingRequests
        .map(
          (request) => `
            <li>
              <span><strong>${escapeHtml(request.display_name || "Member")}</strong>
              <small>${request.kind === "invite" ? `Invited by ${escapeHtml(request.requested_by_name || "a group admin")}` : "Applied to join"} · ${escapeHtml(formatDate(request.created_at))}</small></span>
              <span>
                <button type="button" class="button button-primary" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="true">Approve</button>
                <button type="button" class="button button-outline" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="false">Decline</button>
              </span>
            </li>`,
        )
        .join("")
    : "<li>No pending requests.</li>";

  const eventPlayersByEvent = {};
  const matchScoresByEvent = {};
  const scoreEventIds = [
    ...new Set(
      profile?.role === "admin"
        ? (events || []).map((event) => event.event_id)
        : (sltcHistory || [])
            .filter((entry) => entry.entered && entry.event_id)
            .map((entry) => entry.event_id),
    ),
  ];
  await Promise.all(
    scoreEventIds.map(async (eventId) => {
      const [players, scores] = await Promise.all([
        profile?.role === "admin"
          ? rpcData(supabase, "community_sltc_event_players", {
              target_event_id: eventId,
            }).catch(() => [])
          : Promise.resolve([]),
        rpcData(supabase, "community_list_sltc_match_scores", {
          target_event_id: eventId,
        }).catch(() => []),
      ]);
      eventPlayersByEvent[eventId] = players || [];
      matchScoresByEvent[eventId] = scores || [];
    }),
  );

  const sltcHtml = !isMember && profile?.role !== "admin"
    ? ""
    : `
      <section class="member-panel" aria-labelledby="group-sltc-title">
        <div class="member-kicker">SQUASH LEVELS TEAM CHALLENGE</div>
        <h2 id="group-sltc-title">Event entry</h2>
        ${
          upcomingEvents.length
            ? upcomingEvents
                .map((event) => {
                  const existing = entriesByEvent[event.event_id];
                  return `
                    <div class="group-sltc-event">
                      <h3>${escapeHtml(event.title)} — ${escapeHtml(formatDate(event.starts_at))}</h3>
                      <p class="member-copy">Entries close ${escapeHtml(formatDateTime(event.entry_deadline))}. ${escapeHtml(event.notes || "")}</p>
                      ${
                        existing
                          ? `<p class="member-copy">Entered by ${escapeHtml(existing.entered_by_name || "a group admin")}: <strong>${(existing.squad_names || []).map(escapeHtml).join(", ")}</strong>.</p>`
                          : ""
                      }
                      ${
                        isGroupAdmin
                          ? `
                            <form data-sltc-entry-form data-event-id="${escapeHtml(event.event_id)}">
                              <p class="member-copy">Pick up to five squad members:</p>
                              <div class="group-squad-grid">
                              ${members
                                .map(
                                  (member) => `
                                    <label class="group-squad-option">
                                      <input type="checkbox" name="squad" value="${escapeHtml(member.user_id)}" />
                                      ${escapeHtml(member.display_name || "Member")}
                                    </label>`,
                                )
                                .join("")}
                              </div>
                              <button type="submit" class="button button-primary">${existing ? "Update entry" : "Enter group"}</button>
                            </form>`
                          : `<p class="member-note">Only group admins can enter the group. Ask an admin to submit the squad.</p>`
                      }
                    </div>`;
                })
                .join("")
            : `<p class="member-copy">No upcoming SLTC events are open for entry.</p>`
        }
      </section>`;

  const scoreWindowOpen = (event) => {
    if (profile?.role === "admin") return true;
    if (event.scores_closed) return false;
    const now = Date.now();
    const close = event.scores_close_at
      ? new Date(event.scores_close_at).getTime()
      : Infinity;
    return now >= new Date(event.starts_at).getTime() && now <= close;
  };
  const canEnterScoresFor = (event) =>
    (group.my_role === "owner" ||
      group.my_role === "admin" ||
      group.my_role === "captain" ||
      profile?.role === "admin") &&
    scoreWindowOpen(event);

  const matchListHtml = (scores) =>
    scores.length
      ? `<ul class="group-member-list sltc-match-list">${scores
          .map(
            (score) => `
            <li>
              <span><strong>${escapeHtml(score.player_name)}</strong>
              <small>vs ${escapeHtml(score.opponent_name)} · ${score.games?.length ? `${escapeHtml(formatSltcGameScores(score.games))} · ` : ""}${Number(score.points) > 0 ? "+" : ""}${escapeHtml(Number(score.points).toLocaleString())} pt${Number(score.points) === 1 ? "" : "s"}${score.player_won === true ? " · Won" : score.player_won === false ? " · Lost" : ""}</small></span>
              ${score.can_remove ? `<button type="button" class="button button-outline" data-sltc-score-remove="${escapeHtml(score.match_score_id)}">Remove</button>` : ""}
            </li>`,
          )
          .join("")}</ul>`
      : "";

  const enteredSltcHistory = (sltcHistory || [])
    .filter((entry) => entry.entered && entry.event_id)
    .sort((a, b) => {
      const aEvent = (events || []).find(
        (candidate) => candidate.event_id === a.event_id,
      );
      const bEvent = (events || []).find(
        (candidate) => candidate.event_id === b.event_id,
      );
      return (
        new Date(aEvent?.starts_at || a.starts_at || 0) -
        new Date(bEvent?.starts_at || b.starts_at || 0)
      );
    });

  const enteredStageTabs = enteredSltcHistory
    .map((entry) => {
      const event = (events || []).find(
        (candidate) => candidate.event_id === entry.event_id,
      );
      return event ? { event, entry } : null;
    })
    .filter(Boolean);
  const activeStageTab = groupEntered && groupProfileTab?.startsWith("stage-")
    ? enteredStageTabs.find(
        (tab) => tab.event.event_id === groupProfileTab.slice("stage-".length),
      )
    : null;
  const stageHtml = activeStageTab
    ? `
      <section class="member-panel" aria-labelledby="group-stage-title">
        <div class="member-kicker">SLTC STAGE</div>
        <h2 id="group-stage-title">${escapeHtml(formatStageDate(activeStageTab.event.starts_at))}</h2>
        <p class="member-copy">Entered squad: <strong>${(activeStageTab.entry.squad_names || []).map(escapeHtml).join(", ")}</strong></p>
        ${await renderSltcEnterResultsPage(supabase, profile, activeStageTab.event.event_id)}
      </section>`
    : "";

  const sltcScoresHtml = !isMember && profile?.role !== "admin"
    ? ""
    : `
      <section class="member-panel" aria-labelledby="group-sltc-scores-title">
        <div class="member-kicker">ON THE NIGHT</div>
        <h2 id="group-sltc-scores-title">Enter SLTC results</h2>
        <p class="member-copy">Results are entered on the dedicated Enter Results page: captains enter each match for their own team there (game scores like <strong>11-9, 8-11</strong>) from the event start until the end of that day, and it goes straight onto the SLTC scorecard. A team can only enter results once its squad has been entered for that event above.${profile?.role === "admin" ? " As site admin you can also enter for any team on any event, historic included, and use the extras below." : ""}</p>
        <p><button type="button" class="button button-primary" data-page-id="sltc-enter-results">Enter results</button></p>
        ${
          profile?.role === "admin"
            ? `
          <p class="member-copy">Site admin extras: add a historic event or a team for any event below, and lock score entry when you're done. To record a match, use Enter results above (any stage or team).</p>
          <form data-sltc-create-event-form class="account-form sltc-create-event-form">
            <label><span>Event title</span><input name="title" type="text" maxlength="120" required placeholder="e.g. Squash Levels Team Challenge" /></label>
            <label><span>Starts at</span><input name="starts_at" type="datetime-local" required /></label>
            <label><span>Season</span><input name="season" type="text" maxlength="80" placeholder="e.g. Season 3" /></label>
            <label><span>Notes</span><input name="notes" type="text" maxlength="500" /></label>
            <button class="button button-primary" type="submit">Add event</button>
          </form>`
            : ""
        }
        ${
          profile?.role === "admin"
            ? (events || [])
                .map((event) => {
                  const players = eventPlayersByEvent[event.event_id] || [];
                  const entriesMap = new Map();
                  for (const player of players) {
                    if (!entriesMap.has(player.entry_id)) {
                      entriesMap.set(player.entry_id, {
                        groupId: player.group_id,
                        groupName: player.group_name,
                        players: [],
                      });
                    }
                    entriesMap.get(player.entry_id).players.push(player);
                  }
                  const allScores = matchScoresByEvent[event.event_id] || [];
                  return `
        <div class="group-sltc-event">
          <h3>${escapeHtml(event.title)} — ${escapeHtml(formatDate(event.starts_at))}</h3>
          <form data-sltc-lock-form data-event-id="${escapeHtml(event.event_id)}" class="sltc-lock-form">
            <span class="member-note">${event.scores_closed ? "Score entry is locked." : event.scores_close_at ? `Scores close ${escapeHtml(formatDateTime(event.scores_close_at))}.` : "Score entry closes at the end of the event day."}</span>
            <button class="button button-outline" type="submit" name="action" value="${event.scores_closed ? "unlock" : "lock"}">${event.scores_closed ? "Unlock score entry" : "Lock score entry"}</button>
          </form>
          <form data-sltc-update-event-form data-event-id="${escapeHtml(event.event_id)}" class="account-form sltc-create-event-form">
            <label><span>Event title</span><input name="title" type="text" maxlength="120" required value="${escapeHtml(event.title || "")}" /></label>
            <label><span>Starts at</span><input name="starts_at" type="datetime-local" required value="${dateTimeLocalValue(event.starts_at)}" /></label>
            <label><span>Season</span><input name="season" type="text" maxlength="80" value="${escapeHtml(event.season || "")}" placeholder="e.g. Season 3" /></label>
            <label><span>Notes</span><input name="notes" type="text" maxlength="500" value="${escapeHtml(event.notes || "")}" /></label>
            <button class="button button-outline" type="submit">Save event</button>
          </form>
          ${entriesMap.size ? "" : `<p class="member-copy">No teams entered for this event yet.</p>`}
          ${[...entriesMap.entries()]
            .map(([entryId, entryInfo]) => {
              const entryScores = allScores.filter(
                (score) => score.entry_id === entryId,
              );
              return `
          <p class="member-copy"><strong>${escapeHtml(entryInfo.groupName)}</strong>${entryScores.length ? ` — ${entryScores.reduce((total, score) => total + Number(score.points || 0), 0).toLocaleString()} pts from ${entryScores.length} games` : ""}</p>
          ${matchListHtml(entryScores)}`;
            })
            .join("")}
          <form data-admin-sltc-entry-form data-event-id="${escapeHtml(event.event_id)}" class="sltc-admin-entry-form">
            <label><span>Team name</span><input name="team_name" type="text" maxlength="120" placeholder="For a team with no group" /></label>
            <label><span>Existing group (optional)</span><select name="group_id"><option value="">No group — ad-hoc team</option>${adminGroupOptions}</select></label>
            <button class="button button-outline" type="submit">Add team entry</button>
          </form>
        </div>`;
                })
                .join("")
            : enteredSltcHistory.length
              ? enteredSltcHistory
                  .map((entry) => {
                  const event = (events || []).find(
                    (candidate) => candidate.event_id === entry.event_id,
                  );
                  if (!event) return "";
                  const myScores = (
                    matchScoresByEvent[event.event_id] || []
                  ).filter((score) => score.entry_id === entry.entry_id);
                  return `
        <div class="group-sltc-event">
          <h3>${escapeHtml(event.title)} — ${escapeHtml(formatDate(event.starts_at))}</h3>
          ${
            myScores.length
              ? `<p class="member-copy">Team points so far: <strong>${myScores.reduce((total, score) => total + Number(score.points || 0), 0).toLocaleString()} pts</strong> from ${myScores.length} game${myScores.length === 1 ? "" : "s"}.</p>`
              : ""
          }
          ${
            canEnterScoresFor(event)
              ? ""
              : `<p class="member-note">Score entry ${event.scores_closed ? "is locked by a site admin" : `opens at the event start (${escapeHtml(formatDateTime(event.starts_at))}) and closes ${event.scores_close_at ? escapeHtml(formatDateTime(event.scores_close_at)) : "at the end of the event day"}`}.</p>`
          }
          ${matchListHtml(
            myScores.map((score) => ({
              ...score,
              can_remove: Boolean(
                score.can_remove && canEnterScoresFor(event),
              ),
            })),
          )}
        </div>`;
                })
                .join("")
            : `<p class="member-copy">Enter a squad for an event above, then enter its results here on the night.</p>`
        }
      </section>`;

  const profileRankEntry = standingsRows?.length
    ? computeGroupHighScores(allGroups, standingsRows).entries.find(
        (entry) => entry.group?.group_id === group.group_id,
      )
    : null;
  const profileRank = profileRankEntry?.rank ?? null;
  const rankCircleHtml = profileRank
    ? `<span class="sltc-placement sltc-placement-${profileRank}" title="Ranked ${profileRank} in group high scores">${profileRank}</span>`
    : "";

  const heroMembers = [
    ...members.map((member) => ({
      displayName: member.display_name || "Member",
      playerKey: member.player_key || null,
      level: Number(member.level ?? 1),
      isOnline: Boolean(member.is_online),
      isFriend: friendIdSet.has(member.user_id),
      linkable: Boolean(member.share_stats && member.player_key),
    })),
    ...(seedPlayersRows || [])
      .filter((seeded) => seeded.group_id === group.group_id)
      .filter(
        (seeded) =>
          !(
            seeded.claimed_user_id && memberIds.has(seeded.claimed_user_id)
          ) &&
          !directPlayerKeys.has((seeded.player_key || "").trim().toLowerCase()),
      )
      .map((seeded) => ({
        displayName: seeded.display_name || seeded.player_key || "Player",
        playerKey: seeded.player_key || null,
        level: Number(seeded.level ?? 1),
        isOnline: Boolean(seeded.is_online),
        isFriend: Boolean(
          seeded.claimed_user_id && friendIdSet.has(seeded.claimed_user_id),
        ),
        linkable: Boolean(
          seeded.player_key && (!seeded.claimed_user_id || seeded.share_stats),
        ),
      })),
  ].sort((a, b) => {
    if (a.isFriend !== b.isFriend) return a.isFriend ? -1 : 1;
    if (a.isOnline !== b.isOnline) return a.isOnline ? -1 : 1;
    if (b.level !== a.level) return b.level - a.level;
    return a.displayName.localeCompare(b.displayName);
  });
  const heroOnlineCount = heroMembers.filter((member) => member.isOnline).length;
  const heroFriendCount = heroMembers.filter((member) => member.isFriend).length;
  const heroMembersHtml = heroMembers
    .map(
      (member) => `
        <li${member.isOnline ? ` class="is-online"` : ""}>
          <span class="friends-presence-dot" aria-hidden="true"></span>
          <span>${member.linkable && member.playerKey ? `<button type="button" class="group-member-link" data-player-profile-key="${escapeHtml(member.playerKey)}">${escapeHtml(member.displayName)}</button>` : `<strong>${escapeHtml(member.displayName)}</strong>`}</span>
          ${levelBadgeHtml(member.level)}
        </li>`,
    )
    .join("");

  const sltcPointsByPlayerName = new Map();
  for (const row of standingsRows || []) {
    if (
      !(
        row.group_id === group.group_id ||
        row.team_name.trim().toLowerCase() ===
          group.name.trim().toLowerCase()
      )
    )
      continue;
    for (const player of row.squad_points || []) {
      if (!player?.name) continue;
      const key = player.name.trim().toLowerCase();
      sltcPointsByPlayerName.set(
        key,
        (sltcPointsByPlayerName.get(key) || 0) + Number(player.points || 0),
      );
    }
  }
  const insideMembersHtml = [...heroMembers]
    .map((member) => ({
      ...member,
      sltcPoints:
        sltcPointsByPlayerName.get(member.displayName.trim().toLowerCase()) ||
        0,
    }))
    .sort((a, b) => {
      if (b.sltcPoints !== a.sltcPoints) return b.sltcPoints - a.sltcPoints;
      if (a.isFriend !== b.isFriend) return a.isFriend ? -1 : 1;
      if (a.isOnline !== b.isOnline) return a.isOnline ? -1 : 1;
      if (b.level !== a.level) return b.level - a.level;
      return a.displayName.localeCompare(b.displayName);
    })
    .map(
      (member) => `
        <li${member.isOnline ? ` class="is-online"` : ""}>
          <span class="friends-presence-dot" aria-hidden="true"></span>
          <span>${member.linkable && member.playerKey ? `<button type="button" class="group-member-link" data-player-profile-key="${escapeHtml(member.playerKey)}">${escapeHtml(member.displayName)}</button>` : `<strong>${escapeHtml(member.displayName)}</strong>`}</span>
          ${levelBadgeHtml(member.level)}
          <span class="group-chip">${member.sltcPoints.toLocaleString()} pts</span>
        </li>`,
    )
    .join("");

  const groupPointsFeedItems = (() => {
    const cards = [...(scorecardRows || [])].sort(
      (a, b) => new Date(a.starts_at) - new Date(b.starts_at),
    );
    const allTimeByKey = new Map();
    for (const entry of computeGroupHighScores(allGroups, standingsRows)
      .entries) {
      const key = entry.group
        ? entry.group.group_id
        : `name:${entry.historicalName.toLowerCase()}`;
      allTimeByKey.set(key, Number(entry.points || 0));
    }
    const cumulativeByKey = new Map(allTimeByKey);
    for (const card of cards) {
      for (const team of card.teams || []) {
        const key = team.group_id || `name:${team.team_name.toLowerCase()}`;
        cumulativeByKey.set(
          key,
          (cumulativeByKey.get(key) || 0) - Number(team.points || 0),
        );
      }
    }
    const rankForKey = (key) => {
      const points = cumulativeByKey.get(key) || 0;
      return (
        1 +
        [...cumulativeByKey.values()].filter((value) => value > points)
          .length
      );
    };
    const groupKey = group.group_id;
    const items = [];
    for (const card of cards) {
      const team = (card.teams || []).find(
        (candidate) =>
          candidate.group_id === group.group_id ||
          candidate.team_name.trim().toLowerCase() ===
            group.name.trim().toLowerCase(),
      );
      if (!team) continue;
      const rankBefore = rankForKey(groupKey);
      for (const candidate of card.teams || []) {
        const key =
          candidate.group_id || `name:${candidate.team_name.toLowerCase()}`;
        cumulativeByKey.set(
          key,
          (cumulativeByKey.get(key) || 0) + Number(candidate.points || 0),
        );
      }
      const rankAfter = rankForKey(groupKey);
      const rankText =
        rankAfter !== rankBefore
          ? ` · ${group.name} ${ordinalPosition(rankBefore)} → ${ordinalPosition(rankAfter)}`
          : "";
      for (const player of team.players || []) {
        if (!player?.name || !Number(player.points || 0)) continue;
        items.push({
          kind: "sltc",
          actor_name: player.name,
          detail: `earned ${Number(player.points).toLocaleString()} pts for ${group.name}${rankText}`,
          created_at: card.starts_at,
        });
      }
    }
    return items;
  })();
  const overviewFeedItems = [...(feed || []), ...groupPointsFeedItems]
    .sort((a, b) => new Date(b.created_at) - new Date(a.created_at))
    .slice(0, 20);

  const myMember = members.find((member) => member.user_id === profile?.user_id);
  const canEnterAnyScore = (events || []).some((event) =>
    canEnterScoresFor(event),
  );
  const canManage = Boolean(group.my_role) || profile?.role === "admin";
  const canEditDescription =
    group.my_role === "owner" ||
    group.my_role === "admin" ||
    profile?.role === "admin";
  const tabButton = (key, label) =>
    `<button type="button" class="points-graph-pill${groupProfileTab === key ? " is-active" : ""}" data-group-tab="${key}">${label}</button>`;
  const feedItemHtml = (item) => `
                    <li>
                      <span class="group-feed-dot group-feed-${escapeHtml(item.kind)}" aria-hidden="true"></span>
                      <span><strong>${escapeHtml(item.actor_name || "Member")}</strong> ${escapeHtml(item.detail)}
                      <small>${escapeHtml(formatDateTime(item.created_at))}</small></span>
                    </li>`;

  return `
    <section class="member-page groups-page group-profile-page">
      <button type="button" class="button button-outline" data-page-id="groups">← All groups</button>
      ${
        groupEntered
          ? ""
          : `
      <section class="member-panel">
        <div class="group-hero">
          ${
            logoUrl
              ? group.my_role
                ? `<button type="button" class="group-hero-logo-button" data-group-enter title="Enter group" aria-label="Enter ${escapeHtml(group.name)}"><img class="group-hero-logo" src="${escapeHtml(logoUrl)}" alt="" /></button>`
                : `<img class="group-hero-logo" src="${escapeHtml(logoUrl)}" alt="" />`
              : ""
          }
          <div class="group-hero-main">
        <div class="member-kicker">GROUP PROFILE</div>
        <div class="group-hero-title-row">
          ${rankCircleHtml}
          <h1>${escapeHtml(group.name)}</h1>
          ${
            !group.my_role && !myPending.length
              ? `<button type="button" class="button button-outline" data-group-apply="${escapeHtml(group.group_id)}">Apply to join</button>`
              : group.my_role
                ? `<button type="button" class="button button-outline" data-group-enter>Enter group</button>`
                : ""
          }
        </div>
        <div class="group-hero-notices">
          <span class="group-chip${heroOnlineCount > 0 ? " is-online-now" : ""}">${heroOnlineCount} online now</span>
          ${heroFriendCount ? `<span class="group-chip is-status">${heroFriendCount} friend${heroFriendCount === 1 ? "" : "s"}</span>` : ""}
          <span class="group-chip">Founded ${escapeHtml(formatDate(group.created_at))} · ${groupAgeDays} day${groupAgeDays === 1 ? "" : "s"} old</span>
          <span class="group-chip">Owner: ${founderMember?.share_stats && founderMember?.player_key ? `<button type="button" class="group-member-link" data-player-profile-key="${escapeHtml(founderMember.player_key)}">${escapeHtml(founderMember.display_name || group.creator_name || "a member")}</button>` : escapeHtml(founderMember?.display_name || group.creator_name || "a member")}</span>
        </div>
        ${group.description ? `<p class="member-copy">${escapeHtml(group.description)}</p>` : `<p class="member-copy">No description yet.</p>`}
        ${
          group.welcome_message
            ? `<div class="group-welcome"><div class="member-kicker">WELCOME</div><p class="member-copy group-welcome-text">${escapeHtml(group.welcome_message)}</p></div>`
            : ""
        }
        ${
          heroMembersHtml
            ? `<div class="group-hero-members"><ul class="group-member-list">${heroMembersHtml}</ul></div>`
            : ""
        }
        <div class="group-card-foot">
          <span class="group-chip">${Number(group.member_count || 0)} members</span>
          ${group.my_role ? `<span class="group-chip is-status">You: ${escapeHtml(roleLabel(group.my_role))}</span>` : ""}
        </div>
        ${isMember ? `<p class="member-note">Group discussion lives in <strong>Community → ${escapeHtml(group.name)}</strong>.</p>` : ""}
        ${
          !group.my_role
            ? myPending.length
              ? myPending
                  .map(
                    (request) => `
                      <p class="member-note">${escapeHtml(requestStatusLabel(request))}.</p>
                      ${
                        request.kind === "invite"
                          ? `<button type="button" class="button button-primary" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="true">Accept invitation</button>
                             <button type="button" class="button button-outline" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="false">Decline</button>`
                          : ""
                      }`,
                  )
                  .join("")
              : ""
            : ""
        }
          </div>
        </div>
        <p id="groups-status" class="member-note" role="status" aria-live="polite"></p>
      </section>`
      }

      ${
        group.deletion_requested_at &&
        (profile?.role === "admin" ||
          group.my_role === "owner" ||
          group.my_role === "admin" ||
          group.deletion_requested_by === profile?.user_id)
          ? `
      <section class="member-panel group-deletion-banner" aria-labelledby="group-deletion-title">
        <div class="member-kicker">DELETION REQUESTED</div>
        <h2 id="group-deletion-title">Awaiting site admin confirmation</h2>
        <p class="member-copy">Flagged by ${escapeHtml(group.deletion_requested_by_name || "the owner")} on ${escapeHtml(formatDateTime(group.deletion_requested_at))}. The group keeps working normally until a site admin confirms or cancels.</p>
        ${profile?.role === "admin" ? `<button type="button" class="button button-primary group-delete-button" data-group-confirm-delete="${escapeHtml(group.group_id)}">Confirm deletion</button>` : ""}
        <button type="button" class="button button-outline" data-group-cancel-delete="${escapeHtml(group.group_id)}">Cancel request</button>
      </section>`
          : ""
      }

      ${
        groupEntered
          ? `
      <div class="group-enter-strip">
        ${rankCircleHtml}
        <strong>${escapeHtml(group.name)}</strong>
        <button type="button" class="button button-outline" data-group-exit>← Public profile</button>
      </div>
      <nav class="points-anchor-nav groups-anchor-nav" aria-label="Group profile sections">
        ${tabButton("overview", "Overview")}
        ${tabButton("members", "Members")}
        ${isMember || profile?.role === "admin" ? tabButton("sltc", "SLTC") : ""}
        ${
          isMember || profile?.role === "admin"
            ? enteredStageTabs
                .map(({ event }) =>
                  tabButton(
                    `stage-${event.event_id}`,
                    formatStageDate(event.starts_at),
                  ),
                )
                .join("")
            : ""
        }
        ${canManage ? tabButton("manage", isGroupAdmin ? `Admin (${pendingRequests.length} requests)` : "Admin") : ""}
      </nav>
      <p id="groups-status" class="member-note" role="status" aria-live="polite"></p>`
          : ""
      }

      ${
        groupEntered && groupProfileTab === "overview"
          ? `
      <section class="member-panel" aria-labelledby="group-inside-title">
        <div class="member-kicker">INSIDE THE GROUP</div>
        <h2 id="group-inside-title">You're in${profile?.display_name ? `, ${escapeHtml(profile.display_name.split(/\s+/)[0])}` : ""}.</h2>
        ${
          group.welcome_message
            ? `<div class="group-welcome"><div class="member-kicker">WELCOME</div><p class="member-copy group-welcome-text">${escapeHtml(group.welcome_message)}</p></div>`
            : ""
        }
        <div class="group-card-foot">
          ${group.my_role ? `<span class="group-chip is-status">You: ${escapeHtml(roleLabel(group.my_role))}</span>` : ""}
          ${myMember?.joined_at ? `<span class="group-chip">Joined ${escapeHtml(formatDate(myMember.joined_at))}</span>` : ""}
          ${isGroupAdmin && pendingRequests.length ? `<span class="group-chip is-status">${pendingRequests.length} request${pendingRequests.length === 1 ? "" : "s"} waiting</span>` : ""}
        </div>
        <div class="group-hero-actions">
          <button type="button" class="button button-outline" data-group-forum-group="${escapeHtml(group.group_id)}" data-group-forum-topic="">Open group forum</button>
          ${canEnterAnyScore ? `<button type="button" class="button button-primary" data-page-id="sltc-enter-results">Enter SLTC results</button>` : ""}
          ${isGroupAdmin ? `<button type="button" class="button button-outline" data-group-tab="manage">Admin</button>` : ""}
        </div>
        <h3 class="group-sltc-history-title">Activity</h3>
        ${
          overviewFeedItems.length
            ? `<ul class="group-feed-list">${overviewFeedItems.map(feedItemHtml).join("")}</ul>`
            : `<p class="member-copy">Nothing here yet — joins, discussions, shouts, SLTC entries and points earned will appear here.</p>`
        }
        <p class="member-note">The public profile is the front door — everything in here is for members.</p>
      </section>`
          : ""
      }

      ${
        !groupEntered
          ? `
      <section class="member-panel" aria-labelledby="group-shouts-title">
        <div class="member-kicker">SHOUT BOX</div>
        <h2 id="group-shouts-title">Say hello</h2>
        ${
          canShout
            ? `<form id="group-shout-form" class="account-form">
                <label><span>Leave a shout</span><textarea name="body" rows="2" maxlength="500" required placeholder="Say hello to ${escapeHtml(group.name)}..."></textarea></label>
                <button type="submit" class="button button-primary">Post shout</button>
              </form>`
            : `<p class="member-note">Shout posting unlocks at level 3.</p>`
        }
        ${
          shouts.length
            ? `<ul class="group-shout-list">${shouts
                .map(
                  (shout) => `
                    <li class="group-shout-item">
                      <div class="group-shout-head">
                        ${shout.author_player_key ? `<button type="button" class="group-member-link" data-player-profile-key="${escapeHtml(shout.author_player_key)}">${escapeHtml(shout.author_name || "Member")}</button>` : `<strong>${escapeHtml(shout.author_name || "Member")}</strong>`}
                        ${levelBadgeHtml(shout.author_level)}
                        <time>${escapeHtml(formatDateTime(shout.created_at))}</time>
                        ${shout.can_remove ? `<button type="button" class="button button-outline" data-shout-remove="${escapeHtml(shout.shout_id)}">Remove</button>` : ""}
                      </div>
                      ${shout.is_removed ? `<p class="member-note"><em>This shout was removed.</em></p>` : `<p>${escapeHtml(shout.body)}</p>`}
                    </li>`,
                )
                .join("")}</ul>`
            : `<p class="member-copy">No shouts yet. Be the first to say hello.</p>`
        }
      </section>`
          : ""
      }

      ${
        groupEntered && groupProfileTab === "manage" && isGroupAdmin
          ? `
            <section class="member-panel" aria-labelledby="group-requests-title">
              <div class="member-kicker">MEMBERSHIP</div>
              <h2 id="group-requests-title">Requests and invitations</h2>
              <ul class="group-member-list">${requestsHtml}</ul>
              ${
                invitableFriends.length
                  ? `
                    <form id="group-invite-form" class="account-form">
                      <label><span>Invite a friend</span>
                        <select name="target_user" required>
                          <option value="">Choose a friend…</option>
                          ${invitableFriends
                            .map(
                              (friend) =>
                                `<option value="${escapeHtml(friend.friend_user_id)}">${escapeHtml(friend.friend_name)}</option>`,
                            )
                            .join("")}
                        </select>
                      </label>
                      <button type="submit" class="button button-outline">Send invitation</button>
                    </form>`
                  : ""
              }
            </section>`
          : ""
      }

      ${
        groupEntered && groupProfileTab === "members"
          ? `
      <section class="member-panel" aria-labelledby="group-members-title">
        <div class="member-kicker">MEMBERS</div>
        <h2 id="group-members-title">Who's in the group</h2>
        <div class="group-hero-members"><ul class="group-member-list">${insideMembersHtml || "<li>No members listed.</li>"}</ul></div>
      </section>`
          : ""
      }

      ${
        groupEntered && groupProfileTab === "manage" && canManage
          ? `
      <section class="member-panel" aria-labelledby="group-manage-members-title">
        <div class="member-kicker">WORKINGS</div>
        <h2 id="group-manage-members-title">Manage members</h2>
        <ul class="group-member-list">${manageMembersHtml || "<li>No members listed.</li>"}</ul>
      </section>
      ${
        canEditDescription
          ? `
      <section class="member-panel" aria-labelledby="group-description-title">
        <div class="member-kicker">GROUP PROFILE</div>
        <h2 id="group-description-title">Description</h2>
        <form id="group-name-form" class="account-form">
          <label><span>Group name</span><input name="group_name" type="text" maxlength="100" required value="${escapeHtml(group.name || "")}" /></label>
          <button type="submit" class="button button-outline">Save name</button>
        </form>
        <form id="group-description-form" class="account-form">
          <label><span>What is this group about?</span><textarea name="description" rows="4" maxlength="2000">${escapeHtml(group.description || "")}</textarea></label>
          <button type="submit" class="button button-outline">Save description</button>
        </form>
      </section>`
          : ""
      }
      ${
        group.my_role === "owner" || profile?.role === "admin"
          ? `
      <section class="member-panel" aria-labelledby="group-welcome-title">
        <div class="member-kicker">GROUP WELCOME</div>
        <h2 id="group-welcome-title">Welcome message</h2>
        <p class="member-copy">Shown at the top of the inside Overview and below the description on the public profile.</p>
        <form id="group-welcome-form" class="account-form">
          <label><span>Welcome message</span><textarea name="welcome_message" rows="4" maxlength="1000">${escapeHtml(group.welcome_message || "")}</textarea></label>
          <button type="submit" class="button button-outline">Save welcome message</button>
        </form>
      </section>`
          : ""
      }`
          : ""
      }

      ${
        !groupEntered && feed.length
          ? `
      <section class="member-panel" aria-labelledby="group-latest-title">
        <div class="member-kicker">LATEST ACTIVITY</div>
        <h2 id="group-latest-title">Recently in ${escapeHtml(group.name)}</h2>
        <ul class="group-feed-list">${feed.slice(0, 3).map(feedItemHtml).join("")}</ul>
      </section>`
          : ""
      }

      ${
        !groupEntered && stats
          ? `
      <section class="member-panel" aria-labelledby="group-activity-title">
        <div class="member-kicker">GROUP LIFE</div>
        <h2 id="group-activity-title">Forum activity</h2>
        <div class="group-card-foot">
          <span class="group-chip">${Number(stats.topic_count || 0)} topic${Number(stats.topic_count || 0) === 1 ? "" : "s"}</span>
          <span class="group-chip">${Number(stats.post_count || 0)} post${Number(stats.post_count || 0) === 1 ? "" : "s"}</span>
          ${newestMember ? `<span class="group-chip is-status">Newest: ${escapeHtml(newestMember.display_name || "Member")}</span>` : ""}
        </div>
        ${stats.latest_topic_title ? `<p class="member-copy">Latest discussion: ${stats.latest_topic_id ? `<button type="button" class="group-member-link" data-group-forum-group="${escapeHtml(group.group_id)}" data-group-forum-topic="${escapeHtml(stats.latest_topic_id)}">${escapeHtml(stats.latest_topic_title)}</button>` : `<strong>${escapeHtml(stats.latest_topic_title)}</strong>`} · ${escapeHtml(formatDateTime(stats.latest_post_at))}</p>` : `<p class="member-copy">No forum discussions yet.</p>`}
        <p><button type="button" class="button button-outline" data-group-forum-group="${escapeHtml(group.group_id)}" data-group-forum-topic="">Open group forum</button></p>
      </section>`
          : ""
      }

      ${
        groupEntered &&
        groupProfileTab === "manage" &&
        group.my_role &&
        group.my_role !== "owner"
          ? `
      <section class="member-panel" aria-labelledby="group-membership-title">
        <div class="member-kicker">YOUR MEMBERSHIP</div>
        <h2 id="group-membership-title">Leave this group</h2>
        <p class="member-copy">You are ${escapeHtml(roleLabel(group.my_role).toLowerCase())} of ${escapeHtml(group.name)}. Leaving removes you straight away.</p>
        <button type="button" class="button button-outline" data-group-leave="${escapeHtml(group.group_id)}">Leave group</button>
      </section>`
          : ""
      }

      ${
        groupEntered &&
        groupProfileTab === "manage" &&
        (group.my_role === "owner" ||
          group.my_role === "admin" ||
          profile?.role === "admin")
          ? `
      <section class="member-panel" aria-labelledby="group-logo-title">
        <div class="member-kicker">GROUP LOGO</div>
        <h2 id="group-logo-title">Logo</h2>
        <p class="member-copy">Shown on the group profile and in the header while members are inside the group. With no logo set, the Squash Community logo shows instead.</p>
        ${logoUrl ? `<p><img class="group-hero-logo" src="${escapeHtml(logoUrl)}" alt="Current group logo" /></p>` : ""}
        <form id="group-logo-form" class="account-form">
          <label><span>Upload a logo (image, up to 5 MB — resized to fit 512px)</span><input name="logo" type="file" accept="image/*" required /></label>
          <button type="submit" class="button button-outline">Upload logo</button>
        </form>
        ${
          storedLogoThumbs.length
            ? `<p class="member-note">Or pick one already in storage:</p><div class="group-logo-library">${storedLogoThumbs
                .map(
                  (logo) => `<button type="button" class="group-logo-thumb${logo.path === group.logo_path ? " is-current" : ""}" data-group-logo-use="${escapeHtml(logo.path)}" title="${escapeHtml(logo.path.split("/").pop())}">${logo.url ? `<img src="${escapeHtml(logo.url)}" alt="" />` : ""}</button>`,
                )
                .join("")}</div>`
            : ""
        }
        ${group.logo_path ? `<p><button type="button" class="button button-outline" data-group-logo-remove>Remove logo</button></p>` : ""}
      </section>`
          : ""
      }

      ${
        groupEntered && groupProfileTab === "manage" && group.my_role === "owner"
          ? `
      <section class="member-panel group-danger-zone" aria-labelledby="group-danger-title">
        <h2 id="group-danger-title">Delete this group</h2>
        ${
          group.deletion_requested_at
            ? `<p class="member-copy">Flagged for deletion ${escapeHtml(formatDateTime(group.deletion_requested_at))} by ${escapeHtml(group.deletion_requested_by_name || "the owner")}. A site admin must confirm before ${escapeHtml(group.name)} is disbanded.</p>
               <button type="button" class="button button-outline" data-group-cancel-delete="${escapeHtml(group.group_id)}">Cancel deletion request</button>`
            : `<p class="member-copy">Flagging asks a site admin to confirm deletion — nothing is disbanded yet, and you can cancel any time. If other members have joined and you only want to leave yourself, pass ownership to someone else first (Manage members above), then leave as a regular member.</p>
               <button type="button" class="button button-outline group-delete-button" data-group-flag-delete="${escapeHtml(group.group_id)}">Flag group for deletion</button>`
        }
      </section>`
          : ""
      }

      ${
        !groupEntered && sltcSeasonResults.length
          ? `
      <section class="member-panel" aria-labelledby="group-sltc-record-title">
        <div class="member-kicker">SLTC RECORD</div>
        <h2 id="group-sltc-record-title">Squash Levels Team Challenge</h2>
        <div class="group-card-foot">
          <span class="group-chip">${sltcSeasonResults.length} season${sltcSeasonResults.length === 1 ? "" : "s"} recorded</span>
          <span class="group-chip is-status">${sltcTotalPoints.toLocaleString()} pts all-time</span>
          ${sltcBestPlacement ? `<span class="group-chip">Best finish: #${escapeHtml(sltcBestPlacement)}</span>` : ""}
          ${sltcWins ? `<span class="group-chip is-status">${sltcWins} title${sltcWins === 1 ? "" : "s"}</span>` : ""}
        </div>
        <ul class="group-member-list">
          ${sltcSeasonResults
            .map(
              (row) => `
            <li>
              <span><strong>${escapeHtml(row.season)}</strong> – ${row.placement != null ? ordinalPosition(row.placement) : "—"}</span>
              <span>${Number(row.points || 0).toLocaleString()} pts</span>
            </li>`,
            )
            .join("")}
        </ul>
      </section>`
          : ""
      }

      ${groupProfileTab === "sltc" ? sltcHtml : ""}
      ${groupProfileTab === "sltc" ? sltcScoresHtml : ""}
    </section>
  `;
}

async function renderGroupsList(supabase, profile) {
  await resetGroupEntered(supabase);
  const [
    groups,
    myRequests,
    canCreate,
    standings,
    progressionRules,
    seedPlayers,
  ] = await Promise.all([
    rpcData(supabase, "community_list_groups"),
    rpcData(supabase, "community_my_group_requests").catch(() => []),
    supabase
      .rpc("community_can_use", { ability: "create_group" })
      .then(({ data }) => data === true)
      .catch(() => false),
    rpcData(supabase, "community_sltc_team_standings").catch(() => []),
    rpcData(supabase, "community_list_progression_rules").catch(() => []),
    rpcData(supabase, "community_list_group_seed_players").catch(() => []),
  ]);
  const seededNamesByGroupId = new Map();
  for (const seeded of seedPlayers || []) {
    seededNamesByGroupId.set(
      seeded.group_id,
      `${seededNamesByGroupId.get(seeded.group_id) || ""} ${seeded.display_name || seeded.player_key || ""}`.trim(),
    );
  }
  const createGroupRule = (progressionRules || []).find(
    (rule) => rule.ability_id === "create_group",
  );
  const createGroupMinLevel =
    createGroupRule?.minimum_level != null
      ? Number(createGroupRule.minimum_level)
      : null;
  const createGroupUnlockText =
    createGroupMinLevel != null
      ? `Creating a group unlocks at level ${createGroupMinLevel}.`
      : "";
  const createGroupUnlockNote =
    createGroupMinLevel != null
      ? `You unlock group creation at <strong>level ${createGroupMinLevel}</strong>. Until then, you can still apply to join any group.`
      : `Group creation is locked at your current level. Until then, you can still apply to join any group.`;
  const createGroupLevelMessage =
    createGroupMinLevel != null
      ? `Creating a group requires level ${createGroupMinLevel}.`
      : `Creating a group requires a higher level.`;

  const groupMemberNamesById = new Map();
  await Promise.all(
    groups.map(async (group) => {
      const members = await rpcData(
        supabase,
        "community_list_group_members",
        { target_group_id: group.group_id },
      ).catch(() => []);
      groupMemberNamesById.set(
        group.group_id,
        (members || [])
          .map((member) => member.display_name)
          .filter(Boolean)
          .join(" "),
      );
    }),
  );

  const groupsById = new Map(groups.map((group) => [group.group_id, group]));
  const pendingIncoming = myRequests.filter(
    (request) => request.kind === "invite" && request.status === "pending",
  );

  const roleText = (role) =>
    role === "owner" ? "Owner" : role === "admin" ? "Group admin" : "Member";
  const statusChip = (group) => {
    if (group.my_role) {
      return `<span class="group-chip is-status">You: ${escapeHtml(roleText(group.my_role))}</span>`;
    }
    if (group.my_request_status === "application:pending") {
      return `<span class="group-chip is-status">Application pending</span>`;
    }
    if (group.my_request_status === "invite:pending") {
      return `<span class="group-chip is-status">Invitation pending</span>`;
    }
    return group.my_request_status
      ? `<span class="group-chip is-status">${escapeHtml(group.my_request_status)}</span>`
      : "";
  };

  const { entries: groupHighScores } = computeGroupHighScores(
    groups,
    standings,
  );

  return `
    <section class="member-page groups-page">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">GROUPS OF PLAYERS</p>
          <div class="groups-title-row">
            <h1>Groups</h1>
            ${
              canCreate
                ? `<button type="button" class="button button-primary" data-page-id="create-group">Create group</button>`
                : `<button type="button" class="button button-primary" data-create-group-blocked="true" aria-disabled="true">Create group</button>`
            }
          </div>
          ${
            canCreate
              ? ""
              : `<p id="create-group-level-note" class="member-error create-group-level-note" role="alert" hidden>${createGroupLevelMessage}</p>`
          }
          <p class="member-copy">Squash groups inside the members area: form a group, invite players, plan in your group forum tab in Community, and enter Squash Levels Team Challenge events. ${createGroupUnlockText}</p>
          <div class="groups-search-split">
            <label class="groups-search"><span>Search groups</span><input id="group-search" type="search" placeholder="Name or keyword" /></label>
            <label class="groups-search"><span>Search group members</span><input id="group-member-search" type="search" placeholder="Person's name" /></label>
          </div>
        </div>
      </header>

      ${
        groupHighScores.length
          ? `
      <section class="member-panel" aria-labelledby="group-highscores-title">
        <div class="sltc-team-headrow">
          <div>
            <div class="member-kicker">GROUP HIGH SCORES</div>
            <h2 id="group-highscores-title">Group high scores</h2>
          </div>
        </div>
        <ul class="sltc-team-list group-highscores-list">
          ${groupHighScores
            .map((entry) => {
              const rank = entry.rank;
              const displayName = entry.group
                ? entry.group.name
                : entry.historicalName;
              const groupSearchName = entry.group
                ? `${entry.group.name} ${entry.group.description || ""}`
                : entry.historicalName;
              const memberSearchName = entry.group
                ? `${groupMemberNamesById.get(entry.group.group_id) || ""} ${seededNamesByGroupId.get(entry.group.group_id) || ""}`
                : "";
              return `
            <li class="sltc-team-row" data-group-standings-row="" data-group-standings-name="${escapeHtml(groupSearchName.toLowerCase())}" data-group-standings-members="${escapeHtml(memberSearchName.toLowerCase())}">
              <span class="sltc-placement sltc-placement-${rank}">${rank}</span>
              <div class="sltc-team-main">
                ${
                  entry.group
                    ? `<button type="button" class="group-card-title" data-group-profile-open="${escapeHtml(entry.group.group_id)}">${escapeHtml(displayName)}</button>`
                    : `<strong class="group-card-title">${escapeHtml(displayName)}</strong>`
                }
              </div>
              <strong class="sltc-team-points">${Number(entry.points || 0).toLocaleString()} pts</strong>
              ${
                !entry.group
                  ? ""
                  : !entry.group.my_role && !entry.group.my_request_status
                    ? `<button type="button" class="button button-outline" data-group-apply="${escapeHtml(entry.group.group_id)}">Apply to join</button>`
                    : entry.group.my_request_status
                      ? statusChip(entry.group)
                      : ""
              }
            </li>`;
            })
            .join("")}
        </ul>
        <p id="group-search-empty" class="member-copy" hidden>No groups match your search.</p>
        <p class="member-note">Group points are the sum of its players' points on the scorecards (1 point per game won) — the group layer above the player leaderboard. Earlier-season groups are included too; they don't have a community group profile yet. Member search looks through each group's members.</p>
      </section>`
          : ""
      }

      <p id="groups-status" class="member-note" role="status" aria-live="polite"></p>

      ${
        profile?.role === "admin"
          ? `
      <section class="member-panel" aria-labelledby="group-seed-title">
        <div class="member-kicker">ADMIN SEEDING</div>
        <h2 id="group-seed-title">Add SLTC players to a group</h2>
        <p class="member-copy">Pick a group to see everyone who represented it in SLTC, across all seasons. Adding a player seeds the group with their profile — when they link that profile to their account, they start out in the group.</p>
        <div class="account-form">
          <label><span>Group</span>
            <select id="group-seed-select">
              <option value="">Choose a group…</option>
              ${groups
                .map(
                  (group) =>
                    `<option value="${escapeHtml(group.group_id)}"${group.group_id === groupSeedSelectedId ? " selected" : ""}>${escapeHtml(group.name)}</option>`,
                )
                .join("")}
            </select>
          </label>
        </div>
        <div id="group-seed-results">
          <p class="member-note">Choose a group to see its SLTC players.</p>
        </div>
      </section>`
          : ""
      }

      <div class="groups-sidebar">
          ${
            pendingIncoming.length
              ? `
            <section class="member-panel" aria-labelledby="group-invites-title">
              <div class="member-kicker">INVITATIONS</div>
              <h2 id="group-invites-title">Waiting for your reply</h2>
              <ul class="group-member-list">
                ${pendingIncoming
                  .map(
                    (request) => `
                      <li>
                        <span><strong>${escapeHtml(groupsById.get(request.group_id)?.name || "A group")}</strong>
                        <small>Invited by ${escapeHtml(request.requested_by_name || "a group admin")}</small></span>
                        <span>
                          <button type="button" class="button button-primary" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="true">Accept</button>
                          <button type="button" class="button button-outline" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="false">Decline</button>
                        </span>
                      </li>`,
                  )
                  .join("")}
              </ul>
            </section>`
              : ""
          }

          ${
            canCreate
              ? ""
              : `
            <section class="member-panel">
              <p class="member-copy">${createGroupUnlockNote}</p>
            </section>`
          }
        </div>

    </section>
  `;
}

export async function renderGroupsPage(supabase, profile) {
  try {
    return await renderGroupsList(supabase, profile);
  } catch (error) {
    return groupsErrorPanel(error);
  }
}

export async function renderCreateGroupPage(supabase, profile) {
  const [canCreate, progressionRules] = await Promise.all([
    supabase
      .rpc("community_can_use", { ability: "create_group" })
      .then(({ data }) => data === true)
      .catch(() => false),
    rpcData(supabase, "community_list_progression_rules").catch(() => []),
  ]);
  const createGroupRule = (progressionRules || []).find(
    (rule) => rule.ability_id === "create_group",
  );
  const createGroupMinLevel =
    createGroupRule?.minimum_level != null
      ? Number(createGroupRule.minimum_level)
      : null;
  const createGroupUnlockNote =
    createGroupMinLevel != null
      ? `You unlock group creation at <strong>level ${createGroupMinLevel}</strong>. Until then, you can still apply to join any group from the Groups page.`
      : `Group creation is locked at your current level. Until then, you can still apply to join any group from the Groups page.`;

  return `
    <section class="member-page groups-page create-group-page">
      <button type="button" class="button button-outline" data-page-id="groups">← All groups</button>

      <header class="member-heading">
        <div>
          <p class="member-eyebrow">START SOMETHING</p>
          <h1>Create group</h1>
          <p class="member-copy">Name your group and tell people what it's for. You can change the description later from the group's Manage tab.</p>
        </div>
      </header>

      <p id="groups-status" class="member-note" role="status" aria-live="polite"></p>

      ${
        canCreate
          ? `
            <section class="member-panel" aria-label="Create a group">
              <form id="group-create-form" class="account-form">
                <label><span>Group name</span><input name="name" type="text" minlength="3" maxlength="80" required /></label>
                <label><span>Description</span><textarea name="description" rows="3" maxlength="500"></textarea></label>
                <button type="submit" class="button button-primary">Create group</button>
              </form>
            </section>`
          : `
            <section class="member-panel">
              <p class="member-copy">${createGroupUnlockNote}</p>
            </section>`
      }
    </section>
  `;
}

export function connectGroupsControls(supabase, onChange = () => {}) {
  const page = document.querySelector(".groups-page");
  if (!page) return;

  connectSltcEnterResultsControls(supabase);

  const setStatus = (message, isError = false) => {
    const status = page.querySelector("#groups-status");
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };

  const run = async (action, successMessage) => {
    try {
      const result = await action();
      await onChange();
      const refreshed = document.querySelector("#groups-status");
      if (refreshed && successMessage) {
        refreshed.textContent = successMessage;
      }
      return result;
    } catch (error) {
      console.error("Group action failed:", error);
      setStatus(error.message || "That didn't work. Please try again.", true);
      return null;
    }
  };

  const populateGroupSeedResults = async () => {
    const select = page.querySelector("#group-seed-select");
    const target = page.querySelector("#group-seed-results");
    if (!select || !target) return;
    const selectedGroupId = select.value || "";
    groupSeedSelectedId = selectedGroupId || null;
    if (!selectedGroupId) {
      target.innerHTML = `<p class="member-note">Choose a group to see its SLTC players.</p>`;
      return;
    }
    target.innerHTML = `<p class="member-note" role="status">Loading players…</p>`;
    const [allGroups, standings, registered, members, seedPlayers] =
      await Promise.all([
        rpcData(supabase, "community_list_groups").catch(() => []),
        rpcData(supabase, "community_sltc_team_standings").catch(() => []),
        rpcData(supabase, "community_list_registered_members").catch(() => []),
        rpcData(supabase, "community_list_group_members", {
          target_group_id: selectedGroupId,
        }).catch(() => []),
        rpcData(supabase, "community_list_group_seed_players").catch(
          () => [],
        ),
      ]);
    const selectedGroup = (allGroups || []).find(
      (group) => group.group_id === selectedGroupId,
    );
    if (!selectedGroup) {
      target.innerHTML = `<p class="member-error">That group could not be found.</p>`;
      return;
    }
    const participantsByName = new Map();
    for (const row of standings || []) {
      if (
        !(
          row.group_id === selectedGroupId ||
          row.team_name.trim().toLowerCase() ===
            selectedGroup.name.trim().toLowerCase()
        )
      )
        continue;
      const names = [
        ...(row.squad_points || []).map((player) => player.name),
        ...(row.squad_names || []),
      ];
      for (const name of names) {
        if (!name) continue;
        const key = name.trim().toLowerCase();
        if (!participantsByName.has(key)) {
          participantsByName.set(key, { name, seasons: new Set() });
        }
        participantsByName.get(key).seasons.add(row.season);
      }
    }
    if (!participantsByName.size) {
      target.innerHTML = `<p class="member-copy">No SLTC players recorded for ${escapeHtml(selectedGroup.name)} yet.</p>`;
      return;
    }
    const memberIds = new Set((members || []).map((member) => member.user_id));
    const accountByPlayerKey = new Map();
    const accountByDisplayName = new Map();
    for (const account of registered || []) {
      if (account.player_key) {
        accountByPlayerKey.set(
          account.player_key.trim().toLowerCase(),
          account,
        );
      }
      if (account.display_name) {
        accountByDisplayName.set(
          account.display_name.trim().toLowerCase(),
          account,
        );
      }
    }
    const seededKeys = new Set(
      (seedPlayers || [])
        .filter((seeded) => seeded.group_id === selectedGroupId)
        .map((seeded) => (seeded.player_key || "").trim().toLowerCase()),
    );
    const participants = [...participantsByName.entries()].sort(([a], [b]) =>
      a.localeCompare(b),
    );
    target.innerHTML = `<ul class="group-member-list">${participants
      .map(([key, participant]) => {
        const account =
          accountByPlayerKey.get(key) || accountByDisplayName.get(key);
        const isSeeded =
          seededKeys.has(key) ||
          (account?.player_key &&
            seededKeys.has(account.player_key.trim().toLowerCase()));
        const isDirectMember =
          account && memberIds.has(account.user_id);
        const status = isDirectMember
          ? `<span class="group-chip is-status">Member</span>`
          : isSeeded
            ? `${account ? `<span class="group-chip is-status">Member</span>` : `<span class="group-chip">Seeded</span>`} <button type="button" class="button button-outline" data-group-seed-remove-player="${escapeHtml(participant.name)}">Remove</button>`
            : `<button type="button" class="button button-outline" data-group-seed-add-player="${escapeHtml(participant.name)}">Add to group</button>`;
        return `<li><span><strong>${escapeHtml(participant.name)}</strong><small>${escapeHtml([...participant.seasons].sort().join(" · "))}</small></span><span>${status}</span></li>`;
      })
      .join("")}</ul>`;
  };

  if (page.querySelector("#group-seed-select")?.value) {
    void populateGroupSeedResults();
  }

  page.addEventListener("click", async (event) => {
    const seedAddPlayerButton = event.target.closest(
      "[data-group-seed-add-player]",
    );
    if (seedAddPlayerButton && confirm("Add this player to the group?")) {
      await run(
        () =>
          rpcData(supabase, "community_admin_add_group_player", {
            target_group_id:
              page.querySelector("#group-seed-select")?.value || null,
            target_player_key: seedAddPlayerButton.dataset.groupSeedAddPlayer,
          }),
        "Player added to the group.",
      );
      return;
    }
    const seedRemovePlayerButton = event.target.closest(
      "[data-group-seed-remove-player]",
    );
    if (seedRemovePlayerButton && confirm("Remove this player from the group?")) {
      await run(
        () =>
          rpcData(supabase, "community_admin_remove_group_player", {
            target_group_id:
              page.querySelector("#group-seed-select")?.value || null,
            target_player_key:
              seedRemovePlayerButton.dataset.groupSeedRemovePlayer,
          }),
        "Player removed from the group.",
      );
      return;
    }
    const blockedCreateButton = event.target.closest(
      "[data-create-group-blocked]",
    );
    if (blockedCreateButton) {
      const note = page.querySelector("#create-group-level-note");
      if (note) note.hidden = false;
      return;
    }
    const flagDeleteButton = event.target.closest("[data-group-flag-delete]");
    if (
      flagDeleteButton &&
      confirm("Flag this group for deletion? A site admin must confirm before it is disbanded.")
    ) {
      await run(
        () =>
          rpcData(supabase, "community_flag_group_for_deletion", {
            target_group_id: flagDeleteButton.dataset.groupFlagDelete,
          }),
        "Deletion requested. A site admin must confirm.",
      );
      return;
    }
    const cancelDeleteButton = event.target.closest("[data-group-cancel-delete]");
    if (cancelDeleteButton) {
      await run(
        () =>
          rpcData(supabase, "community_cancel_group_deletion", {
            target_group_id: cancelDeleteButton.dataset.groupCancelDelete,
          }),
        "Deletion request cancelled.",
      );
      return;
    }
    const confirmDeleteButton = event.target.closest("[data-group-confirm-delete]");
    if (
      confirmDeleteButton &&
      confirm("Permanently delete this group? This cannot be undone.")
    ) {
      await run(
        () =>
          rpcData(supabase, "community_confirm_group_deletion", {
            target_group_id: confirmDeleteButton.dataset.groupConfirmDelete,
          }),
        null,
      );
      activeGroupId = null;
      activeGroupProfileId = null;
      await onChange();
      return;
    }
    const scoreRemoveButton = event.target.closest("[data-sltc-score-remove]");
    if (scoreRemoveButton) {
      await run(
        () =>
          rpcData(supabase, "community_remove_sltc_match_score", {
            target_match_score_id: Number(
              scoreRemoveButton.dataset.sltcScoreRemove,
            ),
          }),
        "Game removed.",
      );
      return;
    }
    const enterButton = event.target.closest("[data-group-enter]");
    if (enterButton) {
      groupEntered = true;
      groupProfileTab = "overview";
      await applyGroupBrand(supabase);
      await onChange();
      return;
    }
    const exitButton = event.target.closest("[data-group-exit]");
    if (exitButton) {
      groupEntered = false;
      groupProfileTab = "overview";
      await applyGroupBrand(supabase);
      await onChange();
      return;
    }
    const logoUseButton = event.target.closest("[data-group-logo-use]");
    if (logoUseButton) {
      await run(
        () =>
          rpcData(supabase, "community_set_group_logo", {
            target_group_id: activeGroupId,
            new_logo_path: logoUseButton.dataset.groupLogoUse,
          }),
        "Logo updated.",
      );
      return;
    }
    const logoRemoveButton = event.target.closest("[data-group-logo-remove]");
    if (logoRemoveButton) {
      await run(
        () =>
          rpcData(supabase, "community_set_group_logo", {
            target_group_id: activeGroupId,
            new_logo_path: null,
          }),
        "Logo removed.",
      );
      return;
    }
    const tabButton = event.target.closest("[data-group-tab]");
    if (tabButton) {
      groupProfileTab = tabButton.dataset.groupTab || "overview";
      await onChange();
      return;
    }
    const shoutRemoveButton = event.target.closest("[data-shout-remove]");
    if (shoutRemoveButton) {
      await run(
        () =>
          rpcData(supabase, "community_remove_group_shout", {
            target_shout_id: Number(shoutRemoveButton.dataset.shoutRemove),
          }),
        "Shout removed.",
      );
      return;
    }
    const applyButton = event.target.closest("[data-group-apply]");
    if (applyButton) {
      await run(
        () =>
          rpcData(supabase, "community_request_to_join", {
            target_group_id: applyButton.dataset.groupApply,
          }),
        "Application sent. A group admin will review it.",
      );
      return;
    }
    const respondButton = event.target.closest("[data-request-respond]");
    if (respondButton) {
      await run(
        () =>
          rpcData(supabase, "community_respond_group_request", {
            target_request_id: respondButton.dataset.requestRespond,
            accept_request: respondButton.dataset.requestAccept === "true",
          }),
        respondButton.dataset.requestAccept === "true"
          ? "Done."
          : "Request declined.",
      );
      return;
    }
    const removeMemberButton = event.target.closest("[data-member-remove]");
    if (removeMemberButton && confirm("Remove this member from the group?")) {
      await run(
        () =>
          rpcData(supabase, "community_remove_group_member", {
            target_group_id: activeGroupId,
            target_user_id: removeMemberButton.dataset.memberRemove,
          }),
        "Member removed.",
      );
      return;
    }
    const transferButton = event.target.closest("[data-member-transfer]");
    if (
      transferButton &&
      confirm("Make this member the group owner? You will become a group admin.")
    ) {
      await run(
        () =>
          rpcData(supabase, "community_transfer_group_ownership", {
            target_group_id: activeGroupId,
            target_user_id: transferButton.dataset.memberTransfer,
          }),
        "Ownership transferred.",
      );
      return;
    }
    const leaveButton = event.target.closest("[data-group-leave]");
    if (leaveButton && confirm("Leave this group? This cannot be undone.")) {
      const result = await run(
        () =>
          rpcData(supabase, "community_leave_group", {
            target_group_id: leaveButton.dataset.groupLeave,
          }),
        "You have left the group.",
      );
      if (result !== null) {
        activeGroupId = null;
        await onChange();
      }
      return;
    }
  });

  page.addEventListener("change", async (event) => {
    if (event.target.id === "group-seed-select") {
      await populateGroupSeedResults();
      return;
    }
    const roleSelect = event.target.closest("[data-member-role-select]");
    if (!roleSelect) return;
    await run(
      () =>
        rpcData(supabase, "community_set_group_member_role", {
          target_group_id: activeGroupId,
          target_user_id: roleSelect.dataset.memberRoleSelect,
          target_role: roleSelect.value,
        }),
      "Role updated.",
    );
  });

  page.addEventListener("input", (event) => {
    if (
      event.target.id !== "group-search" &&
      event.target.id !== "group-member-search"
    )
      return;
    const groupQuery = (
      page.querySelector("#group-search")?.value || ""
    )
      .trim()
      .toLowerCase();
    const memberQuery = (
      page.querySelector("#group-member-search")?.value || ""
    )
      .trim()
      .toLowerCase();
    let visible = 0;
    let memberMatches = 0;
    page.querySelectorAll("[data-group-standings-row]").forEach((row) => {
      const matchesGroup =
        !groupQuery ||
        (row.dataset.groupStandingsName || "").includes(groupQuery);
      const memberDataset = row.dataset.groupStandingsMembers || "";
      const matchesMember = !memberQuery || memberDataset.includes(memberQuery);
      if (memberQuery && memberDataset.includes(memberQuery)) {
        memberMatches++;
      }
      row.hidden = !(matchesGroup && matchesMember);
      if (!row.hidden) visible++;
    });
    const emptyNote = page.querySelector("#group-search-empty");
    if (emptyNote) {
      emptyNote.hidden = visible > 0;
      if (!visible) {
        const rawMemberQuery = (
          page.querySelector("#group-member-search")?.value || ""
        ).trim();
        emptyNote.textContent =
          memberQuery && !memberMatches
            ? `${rawMemberQuery} isn't in a group.`
            : "No groups match your search.";
      }
    }
  });

  page.addEventListener("submit", async (event) => {
    const form = event.target;
    if (form.id === "group-logo-form") {
      event.preventDefault();
      const file = new FormData(form).get("logo");
      if (!(file instanceof File) || !file.size) {
        setStatus("Choose a logo image first.", true);
        return;
      }
      if (file.size > 5 * 1024 * 1024) {
        setStatus("Logo must be 5 MB or smaller.", true);
        return;
      }
      let uploadBlob = file;
      let uploadType = file.type || "image/png";
      let extension =
        (file.name.split(".").pop() || "png").toLowerCase().replace(/[^a-z0-9]/g, "") ||
        "png";
      try {
        const bitmap = await createImageBitmap(file);
        const scale = Math.min(1, 512 / Math.max(bitmap.width, bitmap.height));
        if (scale < 1) {
          const canvas = document.createElement("canvas");
          canvas.width = Math.round(bitmap.width * scale);
          canvas.height = Math.round(bitmap.height * scale);
          canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height);
          uploadBlob = await new Promise((resolve) =>
            canvas.toBlob(resolve, "image/png"),
          );
          uploadType = "image/png";
          extension = "png";
        }
        bitmap.close?.();
      } catch {
        // Fall back to uploading the original file.
      }
      const objectPath = `groups/${activeGroupId}/logo-${crypto.randomUUID()}.${extension}`;
      await run(async () => {
        const { error: uploadError } = await supabase.storage
          .from("community-avatars")
          .upload(objectPath, uploadBlob, {
            contentType: uploadType,
            upsert: false,
          });
        if (uploadError) throw uploadError;
        await rpcData(supabase, "community_set_group_logo", {
          target_group_id: activeGroupId,
          new_logo_path: objectPath,
        });
      }, "Logo updated.");
      return;
    }
    if (form.id === "group-create-form") {
      event.preventDefault();
      const data = new FormData(form);
      const created = await run(
        () =>
          rpcData(supabase, "community_create_group", {
            group_name: String(data.get("name") || ""),
            group_description: String(data.get("description") || ""),
          }),
        null,
      );
      if (created) {
        setActiveGroupProfile(created);
        const targetPage = document.querySelector(".groups-page");
        if (targetPage) {
          const opener = document.createElement("button");
          opener.type = "button";
          opener.hidden = true;
          opener.dataset.groupProfileOpen = created;
          targetPage.append(opener);
          opener.click();
          opener.remove();
        } else {
          await onChange();
        }
      }
      return;
    }
    if (form.id === "group-invite-form") {
      event.preventDefault();
      const data = new FormData(form);
      await run(
        () =>
          rpcData(supabase, "community_invite_group_member", {
            target_group_id: activeGroupId,
            target_user_id: String(data.get("target_user") || ""),
          }),
        "Invitation sent.",
      );
      return;
    }
    if (form.id === "group-shout-form") {
      event.preventDefault();
      await run(
        () =>
          rpcData(supabase, "community_add_group_shout", {
            target_group_id: activeGroupId,
            shout_body: String(new FormData(form).get("body") || ""),
          }),
        "Shout posted.",
      );
      return;
    }
    if (form.id === "group-name-form") {
      event.preventDefault();
      await run(
        () =>
          rpcData(supabase, "community_update_group_name", {
            target_group_id: activeGroupId,
            new_group_name: String(new FormData(form).get("group_name") || ""),
          }),
        "Group name saved.",
      );
      return;
    }
    if (form.id === "group-description-form") {
      event.preventDefault();
      await run(
        () =>
          rpcData(supabase, "community_update_group_description", {
            target_group_id: activeGroupId,
            new_description: String(new FormData(form).get("description") || ""),
          }),
        "Description saved.",
      );
      return;
    }
    if (form.id === "group-welcome-form") {
      event.preventDefault();
      await run(
        () =>
          rpcData(supabase, "community_set_group_welcome_message", {
            target_group_id: activeGroupId,
            new_welcome_message: String(
              new FormData(form).get("welcome_message") || "",
            ),
          }),
        "Welcome message saved.",
      );
      return;
    }
    if (form.dataset.sltcUpdateEventForm !== undefined) {
      event.preventDefault();
      const data = new FormData(form);
      const startsAt = String(data.get("starts_at") || "");
      await run(
        () =>
          rpcData(supabase, "community_update_sltc_event", {
            target_event_id: form.dataset.eventId,
            event_title: String(data.get("title") || ""),
            event_starts_at: startsAt ? new Date(startsAt).toISOString() : null,
            event_season: String(data.get("season") || "").trim() || null,
            event_notes: String(data.get("notes") || ""),
          }),
        "Event saved.",
      );
      return;
    }
    if (form.dataset.sltcCreateEventForm !== undefined) {
      event.preventDefault();
      const data = new FormData(form);
      const startsAt = String(data.get("starts_at") || "");
      await run(
        () =>
          rpcData(supabase, "community_create_sltc_event", {
            event_title: String(data.get("title") || ""),
            event_starts_at: startsAt ? new Date(startsAt).toISOString() : null,
            event_season: String(data.get("season") || "").trim() || null,
            event_notes: String(data.get("notes") || ""),
          }),
        "Event added.",
      );
      return;
    }
    if (form.dataset.sltcLockForm !== undefined) {
      event.preventDefault();
      const closed = new FormData(form).get("action") === "lock";
      await run(
        () =>
          rpcData(supabase, "community_set_sltc_scores_closed", {
            target_event_id: form.dataset.eventId,
            closed,
          }),
        closed ? "Score entry locked." : "Score entry unlocked.",
      );
      return;
    }
    if (form.dataset.adminSltcEntryForm !== undefined) {
      event.preventDefault();
      const data = new FormData(form);
      await run(
        () =>
          rpcData(supabase, "community_admin_create_sltc_entry", {
            target_event_id: form.dataset.eventId,
            entry_team_name: String(data.get("team_name") || "").trim() || null,
            entry_group_id: String(data.get("group_id") || "") || null,
          }),
        "Team entry added.",
      );
      return;
    }
    if (form.dataset.sltcEntryForm !== undefined) {
      event.preventDefault();
      const squad = form.querySelectorAll("input[name='squad']:checked");
      if (!squad.length || squad.length > 5) {
        setStatus("Pick between 1 and 5 squad members.", true);
        return;
      }
      await run(
        () =>
          rpcData(supabase, "community_enter_sltc", {
            target_event_id: form.dataset.eventId,
            target_group_id: activeGroupId,
            squad_user_ids: [...squad].map((input) => input.value),
          }),
        "SLTC entry saved.",
      );
    }
  });
}
