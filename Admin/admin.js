import { escapeHtml } from "../shared/html.js";
import { renderTitleConcepts } from "../Public/elements/title/title.js";
import { getAvatarUrl } from "../Membersonly/pages/members/avatars.js";
import {
  importCompetitionData,
  syncCommunityRulesFromSpreadsheet,
} from "../Membersonly/pages/stats/import.js";
import { resetStatsOverview } from "../Membersonly/pages/stats/overview.js";
import { coachSessionSources, syncCoachSessions } from "./coach-session-import.js";
import { loadCoachSessionPages } from "../Public/coach-sessions.js";



function nameParts(name) {
  const parts = String(name || "").toLowerCase().replace(/[^a-z\s-]/g, "")
    .split(/[\s-]+/).filter(Boolean);
  return {
    first: parts[0] || "",
    last: parts[parts.length - 1] || "",
  };
}

function editDistance(first, second) {
  const previous = Array.from({ length: second.length + 1 }, (_, index) => index);
  for (let firstIndex = 1; firstIndex <= first.length; firstIndex += 1) {
    const current = [firstIndex];
    for (let secondIndex = 1; secondIndex <= second.length; secondIndex += 1) {
      current[secondIndex] = Math.min(
        current[secondIndex - 1] + 1,
        previous[secondIndex] + 1,
        previous[secondIndex - 1] +
          (first[firstIndex - 1] === second[secondIndex - 1] ? 0 : 1),
      );
    }
    previous.splice(0, previous.length, ...current);
  }
  return previous[second.length];
}

function similarPlayerPairs(players) {
  const pairs = [];
  for (let firstIndex = 0; firstIndex < players.length; firstIndex += 1) {
    for (let secondIndex = firstIndex + 1; secondIndex < players.length; secondIndex += 1) {
      const firstPlayer = players[firstIndex];
      const secondPlayer = players[secondIndex];
      const firstParts = nameParts(firstPlayer.player_name);
      const secondParts = nameParts(secondPlayer.player_name);
      const sameSurname = firstParts.last === secondParts.last;
      const shorterName = Math.min(firstParts.first.length, secondParts.first.length);
      const firstNamesArePrefixes =
        firstParts.first.startsWith(secondParts.first) ||
        secondParts.first.startsWith(firstParts.first);
      const closeFirstNames =
        firstParts.first[0] === secondParts.first[0] &&
        editDistance(firstParts.first, secondParts.first) <= Math.max(1, Math.floor(shorterName / 3));
      const fullNameDistance = editDistance(
        firstPlayer.player_name.toLowerCase(),
        secondPlayer.player_name.toLowerCase(),
      );
      const fullNameLength = Math.max(
        firstPlayer.player_name.length,
        secondPlayer.player_name.length,
      );
      if (
        (sameSurname && (firstNamesArePrefixes || closeFirstNames)) ||
        fullNameDistance / fullNameLength <= 0.18
      ) {
        const preferred = firstPlayer.player_name.length >= secondPlayer.player_name.length
          ? firstPlayer
          : secondPlayer;
        const source = preferred === firstPlayer ? secondPlayer : firstPlayer;
        pairs.push({
          keep: preferred,
          source,
          score: fullNameDistance / fullNameLength,
        });
      }
    }
  }
  return pairs
    .sort((first, second) => first.score - second.score)
    .slice(0, 40);
}

async function loadPlayerMergeControls(supabase) {
  const [playersResult, exclusionsResult, historyResult] = await Promise.all([
    supabase.rpc("admin_list_player_merge_candidates"),
    supabase.rpc("admin_list_player_merge_exclusions"),
    supabase.rpc("admin_list_player_merge_history"),
  ]);
  if (playersResult.error || exclusionsResult.error || historyResult.error) {
    const error = playersResult.error || exclusionsResult.error || historyResult.error;
    console.error("Player merge tools load failed:", error.message);
    return `<p class="member-error">Player merge tools could not load: ${escapeHtml(error.message)}</p>`;
  }
  const mergePlayers = playersResult.data || [];
  const options = mergePlayers.map((player) =>
    `<option value="${escapeHtml(player.player_key)}">${escapeHtml(player.player_name)} (${escapeHtml(player.player_key)})</option>`,
  ).join("");
  const exclusions = exclusionsResult.data || [];
  const excludedPairs = new Set(exclusions.map(
    ({ first_player_key, second_player_key }) =>
      [first_player_key, second_player_key].sort().join("\u0000"),
  ));
  const suggestions = similarPlayerPairs(mergePlayers).filter(
    ({ keep, source }) =>
      !excludedPairs.has([keep.player_key, source.player_key].sort().join("\u0000")),
  );
  const history = historyResult.data || [];
  return `
    <p class="member-copy">Similar names are suggested below, but you choose which results profile to keep. A merge combines old results and routes future imports of the merged name to the profile you keep.</p>
    ${suggestions.length
      ? `<div class="player-merge-suggestions">
          <h3>Possible name matches</h3>
          <ul>${suggestions.map(({ keep, source }) => `
            <li>
              <span>${escapeHtml(keep.player_name)} <span aria-hidden="true">↔</span> ${escapeHtml(source.player_name)}</span>
              <button class="button button-outline player-merge-pair" type="button" data-keep-key="${escapeHtml(keep.player_key)}" data-source-key="${escapeHtml(source.player_key)}">Choose these</button>
              <button class="button button-outline player-merge-exclude" type="button" data-first-key="${escapeHtml(keep.player_key)}" data-second-key="${escapeHtml(source.player_key)}">Not the same person</button>
              <span class="player-merge-action-status member-note" role="status" aria-live="polite"></span>
            </li>
          `).join("")}</ul>
        </div>`
      : '<p class="member-copy">No close name matches were found. You can still select profiles manually below.</p>'}
    <form id="player-merge-form" class="account-form">
      <label><span>Profile to merge</span><select name="source_player_key" required><option value="">Choose a profile</option>${options}</select></label>
      <label><span>Profile to keep</span><select name="keep_player_key" required><option value="">Choose the profile to keep</option>${options}</select></label>
      <button class="button button-primary" type="submit">Merge player results</button>
      <p id="player-merge-status" class="account-form-status member-note" role="status" aria-live="polite"></p>
    </form>
    <div class="player-merge-history">
      <h3>Recent merges</h3>
      <ul>${history.map((merge) => `
        <li>
          <span>${escapeHtml(merge.merged_player_name)} · ${new Date(merge.merged_at).toLocaleDateString()}</span>
          ${merge.undone_at
            ? `<span>Undone ${new Date(merge.undone_at).toLocaleDateString()}</span>`
            : merge.can_unmerge
              ? `<button class="button button-outline player-merge-undo" type="button" data-merge-id="${escapeHtml(merge.merge_id)}">Undo merge</button>`
              : '<span>Undo later merges first</span>'}
        </li>
      `).join("") || "<li>No merges have been recorded.</li>"}</ul>
      <p id="player-merge-history-status" class="member-note" role="status" aria-live="polite"></p>
    </div>
    ${exclusions.length
      ? `<div class="player-merge-exclusions">
          <h3>Names marked as different people</h3>
          <ul>${exclusions.map((exclusion) => `
            <li>
              <span>${escapeHtml(mergePlayers.find((player) => player.player_key === exclusion.first_player_key)?.player_name || exclusion.first_player_key)} ↔ ${escapeHtml(mergePlayers.find((player) => player.player_key === exclusion.second_player_key)?.player_name || exclusion.second_player_key)}</span>
              <button class="button button-outline player-merge-include" type="button" data-first-key="${escapeHtml(exclusion.first_player_key)}" data-second-key="${escapeHtml(exclusion.second_player_key)}">Allow suggestion</button>
            </li>
          `).join("")}</ul>
        </div>`
      : ""}
  `;
}

async function loadMemberLinkControls(supabase) {
  const [membersResult, playersResult] = await Promise.all([
    supabase.rpc("admin_list_members"),
    supabase.rpc("admin_list_player_keys"),
  ]);
  if (membersResult.error || playersResult.error) {
    const error = membersResult.error || playersResult.error;
    console.error("Admin data load failed:", error);
    return '<p class="member-error" role="status">Admin tools could not load. Check the database setup.</p>';
  }
  const members = membersResult.data || [];
  const unmatchedMembers = members.filter((member) => !member.player_key);
  const linkedPlayerKeys = new Set(
    members.map((member) => member.player_key).filter(Boolean),
  );
  const playerOptions = (playersResult.data || [])
    .filter((player) => !linkedPlayerKeys.has(player.player_key))
    .map((player) =>
      `<option value="${escapeHtml(player.player_key)}">${escapeHtml(player.player_name)} (${escapeHtml(player.player_key)})</option>`,
    )
    .join("");
  const memberRows = unmatchedMembers.map((member) => `
    <tr>
      <td>${escapeHtml(member.email)}</td>
      <td>${member.share_competition_stats ? "Name shown" : "Anonymised"}</td>
      <td>Not linked</td>
      <td>
        <select class="member-player-select" data-user-id="${escapeHtml(member.user_id)}" aria-label="Choose player for ${escapeHtml(member.email)}">
          <option value="">Choose a player</option>${playerOptions}
        </select>
        <button class="button button-outline save-member-match" data-user-id="${escapeHtml(member.user_id)}" type="button">Save match</button>
      </td>
    </tr>
  `).join("");
  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead><tr><th scope="col">Member email</th><th scope="col">Sharing choice</th><th scope="col">Linked player</th><th scope="col">Match player</th></tr></thead>
        <tbody>${memberRows || `<tr><td colspan="4">${members.length ? "All member accounts are linked to player profiles." : "No member accounts are waiting to be linked."}</td></tr>`}</tbody>
      </table>
    </div>
    <p id="admin-message" class="member-note" role="status" aria-live="polite"></p>
  `;
}

async function loadCommunityTitleControls(supabase) {
  const [titlesResult, playersResult] = await Promise.all([
    supabase.rpc("admin_list_community_titles"),
    supabase.rpc("admin_list_player_keys"),
  ]);
  if (titlesResult.error || playersResult.error) {
    const error = titlesResult.error || playersResult.error;
    console.error("Community title tools load failed:", error.message);
    return `<p class="member-error">Community titles could not load: ${escapeHtml(error.message)}. Check that migrations 041 and 042 have been applied.</p>`;
  }
  const titles = titlesResult.data || [];
  const players = playersResult.data || [];
  return `
    <p class="member-copy">The spreadsheet is the source of truth for available titles, ranks and Community Points. Use this form to award a title to a player; their award and points are saved in the database.</p>
    <h3 class="account-subheading">Manually award a title</h3>
    ${
      players.length && titles.length
        ? `<form id="community-title-award-form" class="account-form">
            <label><span>Player</span><select name="player_key" required><option value="">Choose a player</option>${players.map((player) => `<option value="${escapeHtml(player.player_key)}">${escapeHtml(player.player_name)}</option>`).join("")}</select></label>
            <label><span>Title</span><select name="title_id" required><option value="">Choose a title</option>${titles.map((title) => `<option value="${escapeHtml(title.title_id)}">${escapeHtml(title.title)} · Rank ${escapeHtml(title.rank)} · ${Number(title.community_points).toLocaleString()} CP</option>`).join("")}</select></label>
            <label><span>Reason or evidence (optional)</span><input name="award_reason" maxlength="500" /></label>
            <button class="button button-outline" type="submit">Award title</button>
            <p class="account-form-status member-note" role="status" aria-live="polite"></p>
          </form>`
        : '<p class="member-note">A player profile and at least one configured title are required to award a title.</p>'
    }
  `;
}

async function loadGuardianRequests(supabase) {
  const { data: requests, error } = await supabase.rpc("admin_list_guardian_link_requests");
  const { data: members, error: membersError } = await supabase.rpc("admin_list_members");
  if (error || membersError) {
    if (error) console.error("Guardian link request RPC failed:", error);
    if (membersError) console.error("Admin member list RPC failed:", membersError);
    const errors = [
      error && `Guardian request function: ${error.message} (${error.code || "no code"})`,
      membersError && `Member list function: ${membersError.message} (${membersError.code || "no code"})`,
    ].filter(Boolean);
    return `<p class="member-error">Guardian link requests could not be loaded. The guardian tools require migration 009_account_guardians_avatars.sql and an administrator account. Database response: ${escapeHtml(errors.join(" · "))}</p>`;
  }
  const rows = (requests || []).map((request) => {
    const isPlayerRequest = Boolean(
      request.requested_junior_player_key && !request.requested_junior_email,
    );
    const matches = isPlayerRequest
      ? []
      : (members || []).filter(
          (member) =>
            member.email?.toLowerCase() ===
            (request.requested_junior_email || "").toLowerCase(),
        );
    const options = matches.map((member) =>
      `<option value="${escapeHtml(member.user_id)}">${escapeHtml(member.display_name)} (${escapeHtml(member.email)})</option>`,
    ).join("");
    return `
      <tr>
        <td>${escapeHtml(request.guardian_name)}<br><span class="member-note">${escapeHtml(request.guardian_email)}</span></td>
        <td>${isPlayerRequest ? `${escapeHtml(request.junior_name || request.requested_junior_player_key)}<br><span class="member-note">Player profile (no account needed)</span>` : escapeHtml(request.requested_junior_email || "")}</td>
        <td>
          ${
            isPlayerRequest
              ? `<button class="button button-outline guardian-player-approve" type="button" data-request-id="${escapeHtml(request.request_id)}">Link player profile</button>`
              : matches.length
                ? `<select class="guardian-account-select" data-request-id="${escapeHtml(request.request_id)}" aria-label="Junior account for request from ${escapeHtml(request.guardian_name)}"><option value="">Choose matching account</option>${options}</select>
                   <button class="button button-outline guardian-request-approve" type="button" data-request-id="${escapeHtml(request.request_id)}">Link accounts</button>`
                : "No exact email match yet"
          }
          <button class="button button-outline guardian-request-decline" type="button" data-request-id="${escapeHtml(request.request_id)}">Decline</button>
        </td>
      </tr>
    `;
  }).join("");
  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead><tr><th scope="col">Parent account</th><th scope="col">Junior email</th><th scope="col">Admin action</th></tr></thead>
        <tbody>${rows || '<tr><td colspan="3">There are no pending guardian link requests.</td></tr>'}</tbody>
      </table>
    </div>
    <p id="guardian-admin-message" class="member-note" role="status" aria-live="polite"></p>
  `;
}

async function loadCommunityModeratorControls(supabase) {
  const { data: members, error } = await supabase.rpc("admin_list_community_members");
  if (error) {
    console.error("Community moderator list failed:", error.message);
    return '<p class="member-error" role="status">Community moderator controls could not load. Check that the community moderation database update has been applied.</p>';
  }
  const rows = (members || []).map((member) => `
    <tr>
      <td>${escapeHtml(member.player_name)}</td>
      <td>Level ${escapeHtml(member.member_level)}</td>
      <td>${member.is_admin ? "Admin" : member.is_moderator ? "Moderator" : "Member"}</td>
      <td>${member.is_admin
        ? "Administrators already have moderator powers."
        : `<button class="button button-outline community-moderator-toggle" data-user-id="${escapeHtml(member.user_id)}" data-make-moderator="${member.is_moderator ? "false" : "true"}" type="button">${member.is_moderator ? "Remove moderator" : "Make moderator"}</button>`}</td>
    </tr>
  `).join("");
  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead><tr><th scope="col">Linked player</th><th scope="col">Site level</th><th scope="col">Forum role</th><th scope="col">Change role</th></tr></thead>
        <tbody>${rows || '<tr><td colspan="4">No linked member accounts are available yet.</td></tr>'}</tbody>
      </table>
    </div>
    <p id="community-moderator-message" class="member-note" role="status" aria-live="polite"></p>
  `;
}

export async function renderAvatarReviewPanel(supabase) {
  const { data: avatars, error } = await supabase.rpc("community_list_pending_avatars");
  if (error) {
    console.error("Pending avatar review queue failed:", error.message);
    return `
      <section id="avatar-review-panel" class="member-panel admin-panel">
        <h2>Avatar review queue</h2>
        <p class="member-error">The avatar review queue could not load. Check that the account database update has been applied.</p>
      </section>
    `;
  }
  const items = await Promise.all((avatars || []).map(async (avatar) => ({
    ...avatar,
    imageUrl: await getAvatarUrl(supabase, avatar.object_path),
  })));
  return `
    <section id="avatar-review-panel" class="member-panel admin-panel" aria-labelledby="avatar-review-title">
      <div class="member-kicker">COMMUNITY PROFILE</div>
      <h2 id="avatar-review-title">Avatar review queue</h2>
      <p class="member-copy">Avatars are private until approved. Approving a replacement leaves the current approved image visible until this review is complete.</p>
      <div class="avatar-review-list">
        ${items.map((avatar) => `
          <article class="avatar-review-item">
            ${avatar.imageUrl ? `<img src="${escapeHtml(avatar.imageUrl)}" alt="Avatar submitted by ${escapeHtml(avatar.member_name)}" />` : '<div class="avatar-review-placeholder">Image preview unavailable</div>'}
            <div><strong>${escapeHtml(avatar.member_name)}</strong><p class="member-note">Submitted ${escapeHtml(new Date(avatar.submitted_at).toLocaleString())}</p></div>
            <div class="avatar-review-actions">
              <button class="button button-primary avatar-review-action" type="button" data-avatar-id="${escapeHtml(avatar.avatar_id)}" data-approve-avatar="true">Approve</button>
              <button class="button button-outline avatar-review-action" type="button" data-avatar-id="${escapeHtml(avatar.avatar_id)}" data-approve-avatar="false">Decline</button>
            </div>
          </article>
        `).join("") || '<p class="member-copy">There are no avatars waiting for review.</p>'}
      </div>
      <p id="avatar-review-message" class="member-note" role="status" aria-live="polite"></p>
    </section>
  `;
}

async function loadToolGrantData(supabase) {
  const [grantsResult, membersResult] = await Promise.all([
    supabase.rpc("admin_list_member_tool_grants"),
    supabase.rpc("admin_list_members"),
  ]);
  if (grantsResult.error || membersResult.error) {
    const loadError = grantsResult.error || membersResult.error;
    console.error("Member tool grant lists could not load:", loadError.message);
    return null;
  }
  return {
    grants: grantsResult.data || [],
    members: membersResult.data || [],
  };
}

function toolGrantControlsHtml(kickerLabel, tool, scope, data) {
  const matchingGrants = (data?.grants || []).filter(
    (grant) => grant.tool === tool && (!grant.scope || grant.scope === scope),
  );
  const holderIds = new Set(matchingGrants.map((grant) => grant.user_id));
  const unavailable =
    '<p class="member-note">Tool access is unavailable. Check that migration 053 has been applied.</p>';
  const grantList = !data
    ? unavailable
    : data.members
        .map((member) => {
          const held = holderIds.has(member.user_id);
          return held
            ? `<button class="admin-tool-grant-member" type="button" disabled>${escapeHtml(member.display_name)} <span>${escapeHtml(member.email)} · already granted</span></button>`
            : `<button class="admin-tool-grant-member" type="button" data-grant-user="${escapeHtml(member.user_id)}">${escapeHtml(member.display_name)} <span>${escapeHtml(member.email)}</span></button>`;
        })
        .join("") || '<p class="member-note">No member accounts found.</p>';
  const revokeList = !data
    ? unavailable
    : matchingGrants
        .map(
          (grant) =>
            `<button class="admin-tool-grant-member" type="button" data-revoke-user="${escapeHtml(grant.user_id)}">${escapeHtml(grant.display_name)} <span>${escapeHtml(grant.email)}</span></button>`,
        )
        .join("") || '<p class="member-note">No members have this tool yet.</p>';
  return `
      <div class="admin-panel-heading">
        <div class="member-kicker">${escapeHtml(kickerLabel)}</div>
        <div class="admin-tool-grant-controls" data-tool="${escapeHtml(tool)}" data-scope="${escapeHtml(scope)}">
          <button class="button button-outline admin-tool-grant-button" type="button" data-tool-grant-toggle aria-expanded="false">Grant</button>
          <button class="button button-outline admin-tool-grant-button" type="button" data-tool-revoke-toggle aria-expanded="false">Revoke</button>
        </div>
      </div>
      <div class="admin-tool-grant-picker" data-grant-picker hidden>
        <p class="member-note">Choose a member to grant this tool:</p>
        <div class="admin-tool-grant-list">${grantList}</div>
      </div>
      <div class="admin-tool-grant-picker" data-revoke-picker hidden>
        <p class="member-note">Choose a member to remove this tool from:</p>
        <div class="admin-tool-grant-list">${revokeList}</div>
      </div>`;
}

function formatAdminLoginTime(value) {
  if (!value) return "Never";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "Never";
  const todayLabel = new Intl.DateTimeFormat("en-GB", {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    timeZone: "Europe/London",
  }).format(new Date());
  const dateLabel = new Intl.DateTimeFormat("en-GB", {
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    timeZone: "Europe/London",
  }).format(date);
  const timeLabel = new Intl.DateTimeFormat("en-GB", {
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
    timeZone: "Europe/London",
  }).format(date);
  return dateLabel === todayLabel
    ? timeLabel
    : `${dateLabel.slice(0, 5)} ${timeLabel}`;
}

async function loadRecentLoginsPanel(supabase) {
  let body = `<p class="member-copy">Recent logins could not be loaded.</p>`;
  try {
    const { data, error } = await supabase.rpc(
      "community_admin_recent_logins",
    );
    if (error) throw error;
    const rows = data || [];
    body = rows.length
      ? `<ul>${rows
          .map(
            (row) => `
            <li class="admin-login-row">
              <span><strong>${escapeHtml(row.display_name || "Member")}</strong>${row.is_online ? ` <span class="group-chip is-status">Online</span>` : ""}</span>
              <span>${escapeHtml(formatAdminLoginTime(row.last_seen_at))}</span>
            </li>`,
          )
          .join("")}</ul>`
      : `<p class="member-copy">No logins recorded yet.</p>`;
  } catch (error) {
    console.error("Recent logins load failed:", error.message);
    body = `<p class="member-error">Recent logins could not be loaded: ${escapeHtml(error.message)}</p>`;
  }

  return `
    <section class="member-panel admin-panel" aria-labelledby="recent-logins-title">
      <div class="member-kicker">MONITORING</div>
      <h2 id="recent-logins-title">Recent logins</h2>
      <p class="member-copy">Everyone who has logged in, most recent first. Each person appears once — logging in again moves them to the top.</p>
      ${body}
    </section>`;
}

async function loadFounderPanel(supabase) {
  let options = "";
  try {
    const { data, error } = await supabase.rpc("community_list_groups");
    if (error) throw error;
    options = (data || [])
      .map(
        (group) =>
          `<option value="${escapeHtml(group.group_id)}">${escapeHtml(group.name)}</option>`,
      )
      .join("");
  } catch (error) {
    console.error("Group founder panel load failed:", error.message);
  }

  return `
    <section class="member-panel admin-panel" aria-labelledby="admin-founder-title">
      <div class="member-kicker">GROUPS</div>
      <h2 id="admin-founder-title">Change group founder</h2>
      <p class="member-copy">Select a group, then the member who should be its founder (owner). The current founder becomes a group admin.</p>
      <form id="admin-founder-form" class="account-form">
        <label><span>Group</span>
          <select id="admin-founder-group" required>
            <option value="">Choose a group…</option>
            ${options}
          </select>
        </label>
        <label><span>New founder</span>
          <select id="admin-founder-member" required disabled>
            <option value="">Choose a group first</option>
          </select>
        </label>
        <div>
          <button id="admin-founder-submit" class="button button-outline" type="submit" disabled>Change founder</button>
        </div>
      </form>
      <p id="admin-founder-status" class="admin-import-status" role="status" aria-live="polite" hidden></p>
    </section>`;
}

async function loadWelcomeMessagePanel(supabase) {
  let subject = "Welcome to The Squash Community";
  let body = "";
  let loadError = "";
  try {
    const { data, error } = await supabase.rpc("community_get_welcome_message");
    if (error) throw error;
    subject = data?.[0]?.subject || subject;
    body = data?.[0]?.body || "";
  } catch (error) {
    console.error("Welcome message load failed:", error.message);
    loadError = error.message;
  }

  return `
    <section class="member-panel admin-panel" aria-labelledby="welcome-message-title">
      <div class="member-kicker">NEW ACCOUNTS</div>
      <h2 id="welcome-message-title">Welcome message</h2>
      <p class="member-copy">Sent automatically to every new account when it is created, waiting in their inbox. Leave the message empty and save to switch it off.</p>
      ${
        loadError
          ? `<p class="member-error">Current welcome message could not be loaded: ${escapeHtml(loadError)}. Check that migration 081 has been applied.</p>`
          : `
            <form id="welcome-message-form" class="account-form">
              <label><span>Subject</span><input name="subject" type="text" maxlength="120" value="${escapeHtml(subject)}" /></label>
              <label><span>Message</span><textarea name="body" rows="14" maxlength="5000">${escapeHtml(body)}</textarea></label>
              <div>
                <button class="button button-primary" type="submit" name="action" value="save">Save welcome message</button>
                <button class="button button-outline" type="submit" name="action" value="clear">Delete welcome message</button>
              </div>
              <p class="account-form-status member-note" role="status" aria-live="polite"></p>
            </form>`
      }
    </section>`;
}

function connectWelcomeControls(supabase) {
  const form = document.querySelector("#welcome-message-form");
  if (!form) return;
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const status = form.querySelector(".account-form-status");
    const data = new FormData(form);
    const clear = String(data.get("action") || "save") === "clear";
    const { error } = await supabase.rpc("admin_set_welcome_message", {
      welcome_subject: clear ? "" : String(data.get("subject") || ""),
      welcome_body: clear ? "" : String(data.get("body") || ""),
    });
    if (error) {
      console.error("Welcome message save failed:", error.message);
      if (status) {
        status.textContent = `Could not save: ${error.message}`;
        status.classList.add("member-error");
      }
      return;
    }
    if (status) {
      status.textContent = clear
        ? "Welcome message deleted — new accounts will not receive one."
        : "Welcome message saved.";
      status.classList.remove("member-error");
    }
    if (clear) form.reset();
  });
}

function parseSltcGameScores(text, targetScore) {
  const parts = String(text || "")
    .split(/[,;]/)
    .map((part) => part.trim())
    .filter(Boolean);
  if (!parts.length) {
    throw new Error("Enter the game scores, like 11-9, 8-11, 11-7.");
  }
  return parts.map((part) => {
    const match = part.match(/^(\d+)\s*-\s*(\d+)$/);
    if (!match) {
      throw new Error(`"${part}" isn't a game score — use pairs like 11-9.`);
    }
    const player = Number(match[1]);
    const opponent = Number(match[2]);
    return { player, opponent };
  });
}

function formatSltcGameScores(games) {
  return (games || []).map((game) => `${game.player}-${game.opponent}`).join(", ");
}

function sltcDateTimeLocalValue(value) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "";
  const pad = (part) => String(part).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

async function loadSltcEntriesPanel(supabase) {
  let events = [];
  try {
    const { data, error } = await supabase.rpc("community_list_sltc_events");
    if (error) throw error;
    events = (data || []).sort(
      (a, b) => new Date(a.starts_at) - new Date(b.starts_at),
    );
  } catch (error) {
    console.error("SLTC events load failed:", error.message);
  }

  let groups = [];
  try {
    const { data, error } = await supabase.rpc("community_list_groups");
    if (!error) groups = data || [];
  } catch {}
  const groupOptions = groups
    .map(
      (group) =>
        `<option value="${escapeHtml(group.group_id)}">${escapeHtml(group.name)}</option>`,
    )
    .join("");

  const eventSections = await Promise.all(
    events.map(async (event) => {
      let entries = [];
      let scores = [];
      let eventPlayers = [];
      const [entriesResult, scoresResult, playersResult] = await Promise.all([
        supabase
          .rpc("community_list_sltc_entries", {
            target_event_id: event.event_id,
          })
          .then((result) => result, (error) => ({ data: null, error })),
        supabase
          .rpc("community_list_sltc_match_scores", {
            target_event_id: event.event_id,
          })
          .then((result) => result, () => ({ data: null, error: true })),
        supabase
          .rpc("community_sltc_event_players", {
            target_event_id: event.event_id,
          })
          .then((result) => result, () => ({ data: null, error: true })),
      ]);
      if (entriesResult.error) {
        console.error(
          "SLTC entries load failed:",
          entriesResult.error.message || entriesResult.error,
        );
      } else {
        entries = entriesResult.data || [];
      }
      if (!scoresResult.error) scores = scoresResult.data || [];
      if (!playersResult.error) eventPlayers = playersResult.data || [];
      const totalsByEntry = new Map();
      for (const score of scores) {
        const current = totalsByEntry.get(score.entry_id) || { pts: 0, games: 0 };
        current.pts += Number(score.points || 0);
        current.games += 1;
        totalsByEntry.set(score.entry_id, current);
      }
      const eventDate = new Date(event.starts_at).toLocaleDateString([], {
        dateStyle: "medium",
      });
      return `
      <div class="group-sltc-event">
        <h3>${escapeHtml(event.title)} — ${escapeHtml(eventDate)}</h3>
        <p class="member-copy">Entries close ${escapeHtml(new Date(event.entry_deadline).toLocaleString([], { dateStyle: "medium", timeStyle: "short" }))}. ${entries.length} ${entries.length === 1 ? "entry" : "entries"} so far.</p>
        <form data-sltc-lock-form data-event-id="${escapeHtml(event.event_id)}" class="sltc-lock-form">
          <span class="member-note">${event.scores_closed ? "Score entry is locked." : event.scores_close_at ? `Scores close ${escapeHtml(new Date(event.scores_close_at).toLocaleString([], { dateStyle: "medium", timeStyle: "short" }))}.` : "Score entry closes at the end of the event day."}</span>
          <button class="button button-outline" type="submit" name="action" value="${event.scores_closed ? "unlock" : "lock"}">${event.scores_closed ? "Unlock score entry" : "Lock score entry"}</button>
        </form>
        <form data-admin-sltc-event-update-form data-event-id="${escapeHtml(event.event_id)}" class="account-form sltc-create-event-form">
          <label><span>Event title</span><input name="title" type="text" maxlength="120" required value="${escapeHtml(event.title || "")}" /></label>
          <label><span>Starts at</span><input name="starts_at" type="datetime-local" required value="${sltcDateTimeLocalValue(event.starts_at)}" /></label>
          <label><span>Season</span><input name="season" type="text" maxlength="80" value="${escapeHtml(event.season || "")}" placeholder="e.g. Season 3" /></label>
          <label><span>Notes</span><input name="notes" type="text" maxlength="500" value="${escapeHtml(event.notes || "")}" /></label>
          <button class="button button-outline" type="submit">Save event</button>
        </form>
        ${
          entries.length
            ? `<ul class="group-member-list">${entries
                .map((entry) => {
                  const entryScores = scores.filter(
                    (score) => score.entry_id === entry.entry_id,
                  );
                  const ownPlayers = eventPlayers.filter(
                    (player) =>
                      player.entry_id === entry.entry_id && player.user_id,
                  );
                  const opponentGroups = new Map();
                  for (const player of eventPlayers.filter(
                    (candidate) =>
                      candidate.user_id && candidate.entry_id !== entry.entry_id,
                  )) {
                    if (!opponentGroups.has(player.group_name)) {
                      opponentGroups.set(player.group_name, []);
                    }
                    opponentGroups.get(player.group_name).push(player);
                  }
                  return `
                  <li>
                    <span><strong>${escapeHtml(entry.group_name)}</strong>
                    <small>Entered by ${escapeHtml(entry.entered_by_name || "a group admin")} · ${escapeHtml(new Date(entry.entered_at).toLocaleDateString([], { dateStyle: "medium" }))}</small></span>
                    <span>${(entry.squad_names || []).map(escapeHtml).join(", ")}</span>
                    ${totalsByEntry.has(entry.entry_id) ? `<span><strong>${escapeHtml(totalsByEntry.get(entry.entry_id).pts)} pts</strong> from ${escapeHtml(totalsByEntry.get(entry.entry_id).games)} games</span>` : ""}
                    <form data-admin-sltc-score-form data-event-id="${escapeHtml(event.event_id)}" data-entry-id="${escapeHtml(entry.entry_id)}" class="sltc-score-form">
                      ${ownPlayers.length ? `<label><span>Your player</span><select name="player_user"><option value="">Choose a squad player…</option>${ownPlayers.map((player) => `<option value="${escapeHtml(player.user_id)}">${escapeHtml(player.display_name || "Member")}</option>`).join("")}</select></label>` : ""}
                      <label><span>${ownPlayers.length ? "…or type the player name" : "Player name"}</span><input name="player_name" type="text" maxlength="120" placeholder="${ownPlayers.length ? "Late / unregistered player" : "Who played (not in an entered squad)"}" /></label>
                      ${opponentGroups.size ? `<label><span>Opponent</span><select name="opponent"><option value="">Choose an entered player…</option>${[...opponentGroups.entries()].map(([groupName, groupPlayers]) => `<optgroup label="${escapeHtml(groupName)}">${groupPlayers.map((player) => `<option value="${escapeHtml(player.entry_id)}|${escapeHtml(player.user_id)}">${escapeHtml(player.display_name || "Member")}</option>`).join("")}</optgroup>`).join("")}</select></label>` : ""}
                      <label><span>${opponentGroups.size ? "…or type the opponent name" : "Opponent name"}</span><input name="opponent_name" type="text" maxlength="120" placeholder="${opponentGroups.size ? "Late / unentered opponent" : "Who they played"}" /></label>
                      <label><span>Game scores</span><input name="game_scores" type="text" required placeholder="11-9, 8-11, 11-7" /></label>
                      <button class="button button-outline" type="submit">Add match</button>
                    </form>
                    ${entryScores.length ? `<ul class="group-member-list sltc-match-list">${entryScores.map((score) => `<li><span><strong>${escapeHtml(score.player_name)}</strong><small>vs ${escapeHtml(score.opponent_name)} · ${score.games?.length ? `${escapeHtml(formatSltcGameScores(score.games))} · ` : ""}${Number(score.points) > 0 ? "+" : ""}${escapeHtml(Number(score.points).toLocaleString())} pt${Number(score.points) === 1 ? "" : "s"}${score.player_won === true ? " · Won" : score.player_won === false ? " · Lost" : ""}</small></span><button type="button" class="button button-outline" data-admin-sltc-score-remove="${escapeHtml(score.match_score_id)}">Remove</button></li>`).join("")}</ul>` : ""}
                  </li>`;
                })
                .join("")}</ul>`
            : `<p class="member-copy">No entries yet.</p>`
        }
        <form data-admin-sltc-entry-form data-event-id="${escapeHtml(event.event_id)}" class="sltc-admin-entry-form">
          <label><span>Team name</span><input name="team_name" type="text" maxlength="120" placeholder="For a team with no group" /></label>
          <label><span>Existing group (optional)</span><select name="group_id"><option value="">No group — ad-hoc team</option>${groupOptions}</select></label>
          <button class="button button-outline" type="submit">Add team entry</button>
        </form>
      </div>`;
    }),
  );

  return `
    <section class="member-panel admin-panel" aria-labelledby="sltc-entries-title">
      <div class="member-kicker">SQUASH LEVELS TEAM CHALLENGE</div>
      <h2 id="sltc-entries-title">Event entries and results</h2>
      <p class="member-copy">Enter results for any event: pick entered players from the dropdowns, or type any name for historic nights and players not in a squad. The same interface is in each group's SLTC tab.</p>
      <p id="sltc-entries-status" class="member-note" role="status" aria-live="polite"></p>
      <form id="sltc-create-event-form" class="account-form sltc-create-event-form">
        <label><span>Event title</span><input name="title" type="text" maxlength="120" required placeholder="e.g. Squash Levels Team Challenge" /></label>
        <label><span>Starts at</span><input name="starts_at" type="datetime-local" required /></label>
        <label><span>Season</span><input name="season" type="text" maxlength="80" placeholder="e.g. Season 3" /></label>
        <label><span>Notes</span><input name="notes" type="text" maxlength="500" /></label>
        <button class="button button-primary" type="submit">Add event</button>
      </form>
      ${eventSections.length ? eventSections.join("") : `<p class="member-copy">No SLTC events are scheduled yet.</p>`}
    </section>`;
}

function connectSltcResultsControls(supabase, onChange = () => {}) {
  const panel = document
    .querySelector("#sltc-entries-title")
    ?.closest(".admin-panel");
  if (!panel) return;
  panel.addEventListener("submit", async (event) => {
    const status = panel.querySelector("#sltc-entries-status");
    const setStatus = (message, isError = false) => {
      if (!status) return;
      status.textContent = message;
      status.classList.toggle("member-error", isError);
    };

    const updateEventForm = event.target.closest(
      "[data-admin-sltc-event-update-form]",
    );
    if (updateEventForm) {
      event.preventDefault();
      const data = new FormData(updateEventForm);
      const startsAt = String(data.get("starts_at") || "");
      const { error } = await supabase.rpc("community_update_sltc_event", {
        target_event_id: updateEventForm.dataset.eventId,
        event_title: String(data.get("title") || ""),
        event_starts_at: startsAt ? new Date(startsAt).toISOString() : null,
        event_season: String(data.get("season") || "").trim() || null,
        event_notes: String(data.get("notes") || ""),
      });
      if (error) {
        console.error("SLTC event update failed:", error.message);
        setStatus(`Could not save event: ${error.message} (check migration 121 has been applied)`, true);
        return;
      }
      setStatus("Event saved.");
      await onChange();
      return;
    }

    const createEventForm = event.target.closest("#sltc-create-event-form");
    if (createEventForm) {
      event.preventDefault();
      const data = new FormData(createEventForm);
      const startsAt = String(data.get("starts_at") || "");
      const { error } = await supabase.rpc("community_create_sltc_event", {
        event_title: String(data.get("title") || ""),
        event_starts_at: startsAt ? new Date(startsAt).toISOString() : null,
        event_season: String(data.get("season") || "").trim() || null,
        event_notes: String(data.get("notes") || ""),
      });
      if (error) {
        console.error("SLTC event creation failed:", error.message);
        setStatus(`Could not add event: ${error.message} (check migration 118 has been applied)`, true);
        return;
      }
      setStatus("Event added.");
      await onChange();
      return;
    }

    const entryForm = event.target.closest("[data-admin-sltc-entry-form]");
    if (entryForm) {
      event.preventDefault();
      const data = new FormData(entryForm);
      const { error } = await supabase.rpc("community_admin_create_sltc_entry", {
        target_event_id: entryForm.dataset.eventId,
        entry_team_name: String(data.get("team_name") || "").trim() || null,
        entry_group_id: String(data.get("group_id") || "") || null,
      });
      if (error) {
        console.error("SLTC entry creation failed:", error.message);
        setStatus(`Could not add team: ${error.message} (check migration 118 has been applied)`, true);
        return;
      }
      setStatus("Team entry added.");
      await onChange();
      return;
    }

    const scoreForm = event.target.closest("[data-admin-sltc-score-form]");
    if (scoreForm) {
      event.preventDefault();
      const data = new FormData(scoreForm);
      const playerName = String(data.get("player_name") || "").trim();
      const opponentName = String(data.get("opponent_name") || "").trim();
      const opponentRaw = String(data.get("opponent") || "");
      const [opponentEntryId, opponentUserId] = opponentRaw
        ? opponentRaw.split("|")
        : [];
      if (!playerName && !String(data.get("player_user") || "")) {
        setStatus("Choose your player from the dropdown, or type a name.", true);
        return;
      }
      if (!opponentName && !opponentRaw) {
        setStatus("Choose an opponent from the dropdown, or type a name.", true);
        return;
      }
      let gameScores;
      try {
        gameScores = parseSltcGameScores(
          String(data.get("game_scores") || ""),
          11,
        );
      } catch (parseError) {
        setStatus(parseError.message, true);
        return;
      }
      const { error } = await supabase.rpc("community_record_sltc_match", {
        target_event_id: scoreForm.dataset.eventId,
        target_entry_id: scoreForm.dataset.entryId,
        player_user_id: playerName
          ? null
          : String(data.get("player_user") || "") || null,
        player_name: playerName || null,
        opponent_user_id: opponentName ? null : opponentUserId || null,
        opponent_name: opponentName || null,
        opponent_entry_id: opponentEntryId || null,
        game_scores: gameScores,
      });
      if (error) {
        console.error("SLTC score entry failed:", error.message);
        setStatus(`Could not add match: ${error.message} (check migration 132 has been applied)`, true);
        return;
      }
      setStatus("Match added.");
      await onChange();
      return;
    }

    const form = event.target.closest("[data-sltc-lock-form]");
    if (!form) return;
    event.preventDefault();
    const closed = new FormData(form).get("action") === "lock";
    const { error } = await supabase.rpc("community_set_sltc_scores_closed", {
      target_event_id: form.dataset.eventId,
      closed,
    });
    if (error) {
      console.error("SLTC score lock update failed:", error.message);
      if (status) {
        status.textContent = `Could not update score entry: ${error.message} (check migration 112 has been applied)`;
        status.classList.add("member-error");
      }
      return;
    }
    if (status) {
      status.textContent = closed ? "Score entry locked." : "Score entry unlocked.";
    }
    await onChange();
  });
  panel.addEventListener("click", async (event) => {
    const removeButton = event.target.closest(
      "[data-admin-sltc-score-remove]",
    );
    if (!removeButton) return;
    const { error } = await supabase.rpc(
      "community_remove_sltc_match_score",
      {
        target_match_score_id: Number(removeButton.dataset.adminSltcScoreRemove),
      },
    );
    const status = panel.querySelector("#sltc-entries-status");
    if (error) {
      console.error("SLTC score removal failed:", error.message);
      if (status) {
        status.textContent = `Could not remove game: ${error.message}`;
        status.classList.add("member-error");
      }
      return;
    }
    if (status) {
      status.textContent = "Game removed.";
      status.classList.remove("member-error");
    }
    await onChange();
  });
}

export async function renderAdminPage(supabase, profile) {
  const isAdmin = profile.role === "admin";
  const grantedCoachSources = coachSessionSources.filter((source) =>
    (profile.tool_grants || []).some(
      (grant) =>
        grant.tool === "coach_sessions" &&
        (!grant.scope || grant.scope === source.spreadsheetId),
    ),
  );
  const visibleCoachSources = isAdmin ? coachSessionSources : grantedCoachSources;
  if (!isAdmin && !visibleCoachSources.length) {
    return '<section class="member-panel"><p class="member-error">You do not have permission to view this page.</p></section>';
  }
  const buildCoachSessionsPanel = (source, headingHtml, index = 0) => `
      <section class="member-panel admin-panel" aria-labelledby="coach-sessions-title-${index}">
        ${headingHtml}
        <h2 id="coach-sessions-title-${index}">${escapeHtml(source.label)}</h2>
        <p class="member-copy">Pull every tab from ${escapeHtml(source.label)}' spreadsheet into the database. Each saved tab becomes a page in the Racketball section, after Racketball Night, in the standard session layout. Editors only change the values in column C of their tab; run this again after they edit.</p>
        <div class="admin-import-actions">
          <button id="sync-coach-sessions-button-${index}" class="button button-outline" type="button" data-coach-source-index="${index}">Update ${escapeHtml(source.label)}</button>
        </div>
        <p id="sync-coach-sessions-status-${index}" class="admin-import-status" role="status" aria-live="polite" hidden></p>
      </section>`;
  const plainCoachHeading = `
      <div class="admin-panel-heading">
        <div class="member-kicker">COACH SESSIONS</div>
      </div>`;
  if (!isAdmin) {
    return `
    <section id="admin-page" class="member-page" aria-labelledby="admin-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">YOUR TOOLS</p>
          <h1 id="admin-title">Admin</h1>
          <p class="member-copy">This page shows only the tools granted to your account.</p>
        </div>
      </header>
      ${visibleCoachSources
        .map((source, index) => buildCoachSessionsPanel(source, plainCoachHeading, index))
        .join("")}
    </section>
  `;
  }
  const toolGrantData = await loadToolGrantData(supabase);
  return `
    <section id="admin-page" class="member-page" aria-labelledby="admin-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">ACCOUNT ADMINISTRATION</p>
          <h1 id="admin-title">Admin</h1>
          <p class="member-copy">Administrators see every tool. Members with a granted tool only see that tool here.</p>
        </div>
      </header>
      <section class="member-panel admin-panel" aria-labelledby="member-link-title">
        <div class="member-kicker">MEMBER ACCOUNTS</div>
        <h2 id="member-link-title">Link accounts to player profiles</h2>
        <p class="member-copy">Connect a verified member account to their existing competition record.</p>
        ${await loadMemberLinkControls(supabase)}
      </section>
      <section class="member-panel admin-panel" aria-labelledby="player-merge-title">
        <div class="member-kicker">PLAYER DATA</div>
        <h2 id="player-merge-title">Merge duplicate player profiles</h2>
        ${await loadPlayerMergeControls(supabase)}
      </section>
      <section class="member-panel admin-panel" aria-labelledby="community-titles-title">
        <div class="member-kicker">COMMUNITY TITLES</div>
        <h2 id="community-titles-title">Title awards</h2>
        ${await loadCommunityTitleControls(supabase)}
      </section>
      <section class="member-panel admin-panel" aria-labelledby="community-moderators-title">
        <div class="member-kicker">COMMUNITY FORUM</div>
        <h2 id="community-moderators-title">Manage moderators</h2>
        <p class="member-copy">Only linked player accounts can be moderators. Moderators can remove posts, lock topics, and sticky topics.</p>
        ${await loadCommunityModeratorControls(supabase)}
      </section>
      <section class="member-panel admin-panel" aria-labelledby="guardian-requests-title">
        <div class="member-kicker">JUNIOR ACCOUNT OVERSIGHT</div>
        <h2 id="guardian-requests-title">Review parent link requests</h2>
        <p class="member-copy">Verify the requested email and select the matching junior member account to link it to the parent.</p>
        ${await loadGuardianRequests(supabase)}
      </section>
      ${await renderAvatarReviewPanel(supabase)}
      <section class="member-panel admin-panel" aria-labelledby="import-title">
        <div class="member-kicker">COMPETITION DATA</div>
        <h2 id="import-title">Update stats from spreadsheets</h2>
        <p class="member-copy">Update stats imports competition results from the spreadsheets (SLTC is no longer read from the sheet — its points now come from the scorecards system; after filling a stage's scorecards, use Compute this stage on the SLTC Scorecards page to rebuild that stage's stats and points). Use the rules button to sync the Community Points and titles tabs without importing results or scraping teams; do this after changing the rules spreadsheet. Use Update Team stats to scrape Lee (Main/Ladies) and Abshot (Main) players and match fixtures from LeagueMaster and recalculate Community Points; each competition is saved only after its complete scrape succeeds. Apply the <a href="../loginsystem/supabase/migrations/000_baseline_2026-12-14_part3.sql" target="_blank" rel="noopener">2026-12-14 database baseline</a> (or later migrations) and deploy the scraper separately.</p>
        <div>
          <div class="admin-import-actions">
            <button id="import-stats-button" class="button button-outline" type="button">Update stats <span aria-hidden="true">↻</span></button>
            <button id="sync-community-rules-button" class="button button-outline" type="button">Update rules spreadsheet</button>
            <button id="update-team-stats-button" class="button button-outline" type="button">Update Team stats</button>
          </div>
          <p id="import-stats-status" class="admin-import-status" role="status" aria-live="polite" hidden></p>
          <p id="sync-community-rules-status" class="admin-import-status" role="status" aria-live="polite" hidden></p>
        </div>
      </section>
      ${coachSessionSources
        .map((source, index) =>
          buildCoachSessionsPanel(
            source,
            toolGrantControlsHtml("COACH SESSIONS", "coach_sessions", source.spreadsheetId, toolGrantData),
            index,
          ),
        )
        .join("")}
      ${await loadSltcEntriesPanel(supabase)}
      ${loadHelperMembersPanel()}
      ${await loadWelcomeMessagePanel(supabase)}
      ${await loadFounderPanel(supabase)}
      ${await loadRecentLoginsPanel(supabase)}
      <section class="member-panel admin-panel design-tests-panel" aria-labelledby="design-tests-title">
        <div class="member-kicker">BRAND EXPLORATION</div>
        <h2 id="design-tests-title">Design tests</h2>
        <p class="member-copy">Four Club wordmark variations plus the previous title design at position 3. The live title is the lime-accent Club design.</p>
        ${renderTitleConcepts()}
      </section>
    </section>
  `;
}

export function connectAvatarReviewControls(supabase, onChange) {
  const panel = document.querySelector("#avatar-review-panel");
  if (!panel) return;
  panel.addEventListener("click", async (event) => {
    const button = event.target.closest(".avatar-review-action");
    if (!button) return;
    button.disabled = true;
    let error;
    try {
      ({ error } = await supabase.rpc("community_review_avatar", {
        target_avatar_id: button.dataset.avatarId,
        approve_avatar: button.dataset.approveAvatar === "true",
      }));
    } catch (requestError) {
      console.error("Avatar review action failed:", requestError);
      const status = panel.querySelector("#avatar-review-message");
      if (status) status.textContent = "The avatar review could not be saved. Check your connection and try again.";
      button.disabled = false;
      return;
    }
    if (error) {
      console.error("Avatar review action failed:", error.message);
      const status = panel.querySelector("#avatar-review-message");
      if (status) status.textContent = "The avatar review could not be saved. Please try again.";
      button.disabled = false;
      return;
    }
    await onChange();
  });
}

function loadHelperMembersPanel() {
  return `
    <section class="member-panel admin-panel" aria-labelledby="helper-members-title">
      <div class="member-kicker">NON-PLAYER MEMBERS</div>
      <h2 id="helper-members-title">Helper roles and points</h2>
      <p class="member-copy">Parents, guardians, coaches, organisers and other helpers can hold non-player accounts and earn Community Points for helping. Search a member, grant or revoke a helper role, and award points with a reason.</p>
      <form id="helper-search-form" class="account-form">
        <label><span>Search members by name or email</span><input name="query" type="text" maxlength="100" /></label>
        <button class="button button-outline" type="submit">Search</button>
      </form>
      <div id="helper-search-results"></div>
      <div id="helper-target-panel" hidden>
        <p class="member-note">Selected: <strong id="helper-target-name"></strong></p>
        <form id="helper-role-form" class="account-form">
          <label>
            <span>Helper role</span>
            <select name="role">
              <option value="parent_guardian">Parent/guardian</option>
              <option value="coach">Coach</option>
              <option value="organiser">Organiser</option>
              <option value="welcome_host">Welcome host</option>
              <option value="scorer">Scorer</option>
              <option value="photographer">Photographer</option>
              <option value="fixture_secretary">Fixture secretary</option>
              <option value="team_captain">Team captain</option>
            </select>
          </label>
          <div>
            <button class="button button-outline" type="submit" name="action" value="grant">Grant role</button>
            <button class="button button-outline" type="submit" name="action" value="revoke">Revoke role</button>
          </div>
        </form>
        <form id="helper-award-form" class="account-form">
          <label><span>Points to award (1–10000)</span><input name="amount" type="number" min="1" max="10000" required /></label>
          <label><span>Reason</span><input name="reason" type="text" maxlength="200" required placeholder="e.g. Scored SLTC fixtures, January" /></label>
          <button class="button button-primary" type="submit">Award helper points</button>
        </form>
      </div>
      <p id="helper-admin-message" class="member-note" role="status" aria-live="polite"></p>
    </section>`;
}

function connectHelperControls(supabase, onChange = () => {}) {
  const panel = document.querySelector("#helper-members-title")?.closest(".admin-panel");
  if (!panel) return;
  let selectedUser = null;

  const setMessage = (message, isError = false) => {
    const status = panel.querySelector("#helper-admin-message");
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };

  panel.querySelector("#helper-search-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const query = String(new FormData(event.currentTarget).get("query") || "");
    const results = panel.querySelector("#helper-search-results");
    const { data, error } = await supabase.rpc("admin_search_helper_members", {
      search_text: query,
    });
    if (error) {
      console.error("Helper member search failed:", error.message);
      results.innerHTML = `<p class="member-error">Search failed: ${escapeHtml(error.message)}</p>`;
      return;
    }
    const members = data || [];
    results.innerHTML = members.length
      ? `<ul class="account-request-list">${members
          .map(
            (member) => `
              <li>
                <span><strong>${escapeHtml(member.display_name || "Member")}</strong><small>${escapeHtml(member.account_kind || "player")} · ${escapeHtml(member.player_key || "no player profile")} · Roles: ${escapeHtml((member.roles || []).join(", ") || "none")}</small></span>
                <button type="button" class="button button-outline" data-helper-select="${escapeHtml(member.user_id)}" data-helper-name="${escapeHtml(member.display_name || "Member")}">Select</button>
              </li>`,
          )
          .join("")}</ul>`
      : `<p class="member-note">No members match.</p>`;
  });

  panel.addEventListener("click", (event) => {
    const selectButton = event.target.closest("[data-helper-select]");
    if (!selectButton) return;
    selectedUser = {
      id: selectButton.dataset.helperSelect,
      name: selectButton.dataset.helperName,
    };
    const targetPanel = panel.querySelector("#helper-target-panel");
    targetPanel.hidden = false;
    targetPanel.querySelector("#helper-target-name").textContent = selectedUser.name;
  });

  panel.querySelector("#helper-role-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!selectedUser) {
      setMessage("Search and select a member first.", true);
      return;
    }
    const form = event.currentTarget;
    const action = String(new FormData(form).get("action") || "grant");
    const { error } = await supabase.rpc("admin_set_helper_role", {
      target_user_id: selectedUser.id,
      role_name: String(new FormData(form).get("role") || ""),
      grant_role: action === "grant",
    });
    if (error) {
      setMessage(`Role update failed: ${error.message}`, true);
      return;
    }
    setMessage(action === "grant" ? "Helper role granted." : "Helper role revoked.");
    window.dispatchEvent(new CustomEvent("member-profile-updated"));
  });

  panel.querySelector("#helper-award-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!selectedUser) {
      setMessage("Search and select a member first.", true);
      return;
    }
    const form = event.currentTarget;
    const data = new FormData(form);
    const { error } = await supabase.rpc("admin_award_helper_points", {
      target_user_id: selectedUser.id,
      points_amount: Number(data.get("amount")),
      reason_text: String(data.get("reason") || ""),
    });
    if (error) {
      setMessage(`Award failed: ${error.message}`, true);
      return;
    }
    setMessage("Helper points awarded.");
    form.reset();
    await onChange();
  });
}

export function connectAdminControls(supabase, onChange = () => {}) {
  document.querySelectorAll("#admin-page .member-panel").forEach((panel) => {
    const heading = panel.querySelector("h2");
    if (!heading || heading.dataset.adminCollapsible) return;
    heading.dataset.adminCollapsible = "true";
    heading.setAttribute("role", "button");
    heading.setAttribute("tabindex", "0");
    heading.setAttribute("aria-expanded", "false");
    heading.title = "Click to open/close this panel";
    const container = heading.parentElement;
    if (!container) return;
    const body = document.createElement("div");
    body.className = "admin-panel-collapsible";
    body.hidden = true;
    let node = heading.nextSibling;
    while (node) {
      const next = node.nextSibling;
      body.append(node);
      node = next;
    }
    container.append(body);
    const togglePanel = () => {
      body.hidden = !body.hidden;
      heading.setAttribute("aria-expanded", String(!body.hidden));
    };
    heading.addEventListener("click", togglePanel);
    heading.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") {
        event.preventDefault();
        togglePanel();
      }
    });
  });

  connectWelcomeControls(supabase);
  connectHelperControls(supabase, onChange);
  connectSltcResultsControls(supabase, onChange);
  connectMarkSessionsControls(supabase, onChange);

  const founderGroupSelect = document.querySelector("#admin-founder-group");
  const founderMemberSelect = document.querySelector("#admin-founder-member");
  const founderSubmit = document.querySelector("#admin-founder-submit");
  const founderStatus = document.querySelector("#admin-founder-status");
  const setFounderStatus = (message, state = "progress") => {
    if (!founderStatus) return;
    founderStatus.textContent = message;
    founderStatus.dataset.state = state;
    founderStatus.hidden = !message;
  };
  founderGroupSelect?.addEventListener("change", async () => {
    const groupId = founderGroupSelect.value;
    if (!founderMemberSelect) return;
    founderMemberSelect.innerHTML = `<option value="">Loading members…</option>`;
    founderMemberSelect.disabled = true;
    founderSubmit.disabled = true;
    if (!groupId) {
      founderMemberSelect.innerHTML = `<option value="">Choose a group first</option>`;
      return;
    }
    const [membersResult, seedPlayersResult] = await Promise.all([
      supabase.rpc("community_list_group_members", {
        target_group_id: groupId,
      }),
      supabase.rpc("community_list_group_seed_players"),
    ]);
    const directMembers = membersResult.error ? [] : membersResult.data || [];
    const directIds = new Set(directMembers.map((member) => member.user_id));
    const seededClaimed =
      seedPlayersResult.error
        ? []
        : (seedPlayersResult.data || []).filter(
            (seeded) =>
              seeded.group_id === groupId &&
              seeded.claimed_user_id &&
              !directIds.has(seeded.claimed_user_id),
          );
    const options = [
      ...directMembers.map(
        (member) =>
          `<option value="${escapeHtml(member.user_id)}${member.role === "owner" ? " disabled" : ""}">${escapeHtml(member.display_name || "Member")}${member.role === "owner" ? " (current founder)" : ""}</option>`,
      ),
      ...seededClaimed.map(
        (seeded) =>
          `<option value="${escapeHtml(seeded.claimed_user_id)}">${escapeHtml(seeded.display_name || seeded.player_key)}</option>`,
      ),
    ].join("");
    founderMemberSelect.innerHTML = options
      ? `<option value="">Choose a member…</option>${options}`
      : `<option value="">No members found for this group</option>`;
    founderMemberSelect.disabled = !options;
    if (founderSubmit) founderSubmit.disabled = true;
  });
  founderMemberSelect?.addEventListener("change", () => {
    if (founderSubmit) founderSubmit.disabled = !founderMemberSelect.value;
  });
  document
    .querySelector("#admin-founder-form")
    ?.addEventListener("submit", async (event) => {
      event.preventDefault();
      const groupId = founderGroupSelect?.value || "";
      const targetUserId = founderMemberSelect?.value || "";
      if (!groupId || !targetUserId) return;
      const groupName =
        founderGroupSelect.options[founderGroupSelect.selectedIndex]
          ?.textContent || "this group";
      const memberName =
        founderMemberSelect.options[founderMemberSelect.selectedIndex]
          ?.textContent || "this member";
      if (
        !confirm(
          `Make ${memberName} the founder of ${groupName}? The current founder becomes a group admin.`,
        )
      ) {
        return;
      }
      setFounderStatus("Changing founder…");
      const { error } = await supabase.rpc(
        "community_admin_set_group_owner",
        {
          target_group_id: groupId,
          target_user_id: targetUserId,
        },
      );
      if (error) {
        setFounderStatus(
          `Founder could not be changed: ${error.message}`,
          "error",
        );
        return;
      }
      setFounderStatus("Founder changed.", "success");
      await onChange();
    });

  document.querySelectorAll(".admin-tool-grant-controls").forEach((controls) => {
    const panel = controls.closest(".admin-panel");
    if (!panel) return;
    const grantPicker = panel.querySelector("[data-grant-picker]");
    const revokePicker = panel.querySelector("[data-revoke-picker]");
    const grantToggle = controls.querySelector("[data-tool-grant-toggle]");
    const revokeToggle = controls.querySelector("[data-tool-revoke-toggle]");
    const setPanelStatus = (message, state = "progress") => {
      const status = panel.querySelector(".admin-import-status");
      if (!status) return;
      status.textContent = message;
      status.dataset.state = state;
      status.hidden = !message;
    };
    const closePickers = () => {
      if (grantPicker) grantPicker.hidden = true;
      if (revokePicker) revokePicker.hidden = true;
      grantToggle?.setAttribute("aria-expanded", "false");
      revokeToggle?.setAttribute("aria-expanded", "false");
    };
    const togglePicker = (picker, toggle) => {
      if (!picker) return;
      const opening = picker.hidden;
      closePickers();
      if (opening) {
        picker.hidden = false;
        toggle?.setAttribute("aria-expanded", "true");
      }
    };
    grantToggle?.addEventListener("click", () =>
      togglePicker(grantPicker, grantToggle),
    );
    revokeToggle?.addEventListener("click", () =>
      togglePicker(revokePicker, revokeToggle),
    );

    panel.addEventListener("click", async (event) => {
      const grantButton = event.target.closest("[data-grant-user]");
      const revokeButton = event.target.closest("[data-revoke-user]");
      const button = grantButton || revokeButton;
      if (!button || button.disabled) return;
      const isGrant = Boolean(grantButton);
      button.disabled = true;
      setPanelStatus(
        isGrant ? "Granting tool access…" : "Revoking tool access…",
      );
      const { error } = await supabase.rpc(
        isGrant ? "admin_grant_member_tool" : "admin_revoke_member_tool",
        {
          target_user_id: button.dataset.grantUser || button.dataset.revokeUser,
          tool_name: controls.dataset.tool,
          tool_scope: controls.dataset.scope || "",
        },
      );
      if (error) {
        console.error("Member tool access update failed:", error.message);
        setPanelStatus(
          `Tool access could not be ${isGrant ? "granted" : "revoked"}: ${error.message}`,
          "error",
        );
        button.disabled = false;
        return;
      }
      await onChange();
      const refreshedControls = document.querySelector(
        `.admin-tool-grant-controls[data-tool="${controls.dataset.tool}"][data-scope="${controls.dataset.scope}"]`,
      );
      const refreshedPanel = refreshedControls?.closest(".admin-panel");
      const refreshedStatus =
        refreshedPanel?.querySelector(".admin-import-status");
      if (refreshedStatus) {
        refreshedStatus.textContent = isGrant
          ? "Tool granted."
          : "Tool revoked.";
        refreshedStatus.dataset.state = "success";
        refreshedStatus.hidden = false;
      }
    });
  });

  document.querySelector("#community-title-award-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const button = form.querySelector('[type="submit"]');
    const status = form.querySelector(".account-form-status");
    button.disabled = true;
    status.textContent = "Awarding title and updating Community Points…";
    status.classList.remove("member-error");
    let result;
    try {
      result = await supabase.rpc("admin_award_community_title", {
        target_player_key: form.elements.player_key.value,
        target_title_id: form.elements.title_id.value,
        award_reason: form.elements.award_reason.value || null,
      });
    } catch (requestError) {
      console.error("Community title award failed:", requestError);
      status.textContent = "The title could not be awarded. Check your connection and try again.";
      status.classList.add("member-error");
      button.disabled = false;
      return;
    }
    if (result.error) {
      console.error("Community title award failed:", result.error.message);
      status.textContent = `The title could not be awarded: ${result.error.message}`;
      status.classList.add("member-error");
      button.disabled = false;
      return;
    }
    window.dispatchEvent(new CustomEvent("member-profile-updated"));
    await onChange();
  });

  document.querySelectorAll(".player-merge-exclude, .player-merge-include").forEach((button) => {
    button.addEventListener("click", async () => {
      button.disabled = true;
      const excluding = button.matches(".player-merge-exclude");
      const status = button.closest("li")?.querySelector(".player-merge-action-status");
      if (status) {
        status.textContent = excluding
          ? "Saving this name-match preference…"
          : "Restoring this name-match suggestion…";
        status.classList.remove("member-error");
      }
      let result;
      try {
        result = await supabase.rpc(
          excluding ? "admin_mark_player_names_not_same" : "admin_unmark_player_names_not_same",
          {
            first_player_key: button.dataset.firstKey,
            second_player_key: button.dataset.secondKey,
          },
        );
      } catch (requestError) {
        console.error("Player name suggestion update failed:", requestError);
        if (status) {
          status.textContent = "The name-match preference could not be saved. Check your connection and try again.";
          status.classList.add("member-error");
        }
        button.disabled = false;
        return;
      }
      if (result.error) {
        console.error("Player name suggestion update failed:", result.error.message);
        if (status) {
          const migrationMissing = result.error.code === "PGRST202" ||
            result.error.code === "42883";
          status.textContent = migrationMissing
            ? "This database function is not available. Apply migrations 038 and 039, then reload the page."
            : `The name-match preference could not be saved: ${result.error.message}`;
          status.classList.add("member-error");
        }
        button.disabled = false;
        return;
      }
      if (excluding) button.closest("li")?.remove();
      await onChange();
    });
  });

  document.querySelectorAll(".player-merge-undo").forEach((button) => {
    button.addEventListener("click", async () => {
      if (!window.confirm("Undo this merge and restore the separate player profiles?")) return;
      button.disabled = true;
      const status = document.querySelector("#player-merge-history-status");
      let result;
      try {
        result = await supabase.rpc("admin_unmerge_player_profiles", {
          target_merge_id: button.dataset.mergeId,
        });
      } catch (requestError) {
        console.error("Player profile unmerge failed:", requestError);
        if (status) status.textContent = "The merge could not be undone. Check your connection and try again.";
        button.disabled = false;
        return;
      }
      if (result.error) {
        console.error("Player profile unmerge failed:", result.error.message);
        if (status) status.textContent = `The merge could not be undone: ${result.error.message}`;
        button.disabled = false;
        return;
      }
      window.dispatchEvent(new CustomEvent("member-profile-updated"));
      await onChange();
    });
  });

  document.querySelectorAll(".player-merge-pair").forEach((button) => {
    button.addEventListener("click", () => {
      const form = document.querySelector("#player-merge-form");
      if (!form) return;
      form.elements.source_player_key.value = button.dataset.sourceKey;
      form.elements.keep_player_key.value = button.dataset.keepKey;
      form.elements.keep_player_key.focus();
    });
  });

  document.querySelector("#player-merge-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const sourceKey = form.elements.source_player_key.value;
    const keepKey = form.elements.keep_player_key.value;
    const status = form.querySelector("#player-merge-status");
    const button = form.querySelector('[type="submit"]');
    if (!sourceKey || !keepKey || sourceKey === keepKey) {
      status.textContent = "Choose two different player profiles.";
      status.classList.add("member-error");
      return;
    }
    if (!window.confirm("Merge all results from the selected profile into the profile to keep? Administrators can undo this from the merge history.")) return;
    button.disabled = true;
    status.textContent = "Merging player results…";
    status.classList.remove("member-error");
    let result;
    try {
      result = await supabase.rpc("admin_merge_player_profiles", {
        source_player_key: sourceKey,
        keep_player_key: keepKey,
      });
    } catch (requestError) {
      console.error("Player profile merge failed:", requestError);
      status.textContent = "The player profiles could not be merged. Check your connection and try again.";
      status.classList.add("member-error");
      button.disabled = false;
      return;
    }
    if (result.error) {
      console.error("Player profile merge failed:", result.error.message);
      status.textContent = `The player profiles could not be merged: ${result.error.message}`;
      status.classList.add("member-error");
      button.disabled = false;
      return;
    }
    status.textContent = "Player results were merged. Future imports will use the profile you kept.";
    window.dispatchEvent(new CustomEvent("member-profile-updated"));
    await onChange();
  });

  document.querySelectorAll(".save-member-match").forEach((button) => {
    button.addEventListener("click", async () => {
      const targetUserId = button.dataset.userId;
      const select = [...document.querySelectorAll(".member-player-select")]
        .find((item) => item.dataset.userId === targetUserId);
      const status = document.querySelector("#admin-message");
      if (!select?.value) {
        if (status) status.textContent = "Choose an available player before saving the match.";
        return;
      }
      const { error } = await supabase.rpc("admin_link_member", {
        target_user_id: targetUserId,
        target_player_key: select.value,
      });
      if (error) {
        if (status) status.textContent = `Could not save that match: ${error.message}`;
        console.error("Member profile match failed:", error.message);
        return;
      }
      if (status) status.textContent = "Player match saved. Community Member has been unlocked.";
      window.dispatchEvent(new CustomEvent("member-profile-updated"));
    });
  });

  document.querySelectorAll(".community-moderator-toggle").forEach((button) => {
    button.addEventListener("click", async () => {
      button.disabled = true;
      const { error } = await supabase.rpc("admin_set_community_moderator", {
        target_user_id: button.dataset.userId,
        make_moderator: button.dataset.makeModerator === "true",
      });
      const status = document.querySelector("#community-moderator-message");
      if (error) {
        console.error("Community moderator update failed:", error.message);
        if (status) status.textContent = "The moderator role could not be updated. Please try again.";
        button.disabled = false;
        return;
      }
      if (status) status.textContent = "Forum role updated.";
      window.dispatchEvent(new CustomEvent("member-profile-updated"));
    });
  });

  document.querySelectorAll(".guardian-request-approve, .guardian-request-decline").forEach((button) => {
    button.addEventListener("click", async () => {
      const requestId = button.dataset.requestId;
      const approve = button.matches(".guardian-request-approve");
      const select = [...document.querySelectorAll(".guardian-account-select")]
        .find((item) => item.dataset.requestId === requestId);
      const status = document.querySelector("#guardian-admin-message");
      if (approve && !select?.value) {
        if (status) status.textContent = "Choose the matching junior account before linking.";
        return;
      }
      button.disabled = true;
      let error;
      try {
        ({ error } = await supabase.rpc("admin_resolve_guardian_link_request", {
          target_request_id: requestId,
          target_junior_user_id: approve ? select.value : null,
          approve_request: approve,
        }));
      } catch (requestError) {
        console.error("Guardian link request resolution failed:", requestError);
        if (status) status.textContent = "The guardian request could not be resolved. Check your connection and try again.";
        button.disabled = false;
        return;
      }
      if (error) {
        console.error("Guardian link request resolution failed:", error.message);
        if (status) status.textContent = "The guardian request could not be resolved. Please verify the account and try again.";
        button.disabled = false;
        return;
      }
      if (status) {
        status.textContent = approve
          ? "Guardian and junior accounts linked."
          : "Guardian link request declined.";
      }
      window.dispatchEvent(new CustomEvent("member-profile-updated"));
    });
  });

  document.querySelectorAll(".guardian-player-approve").forEach((button) => {
    button.addEventListener("click", async () => {
      const status = document.querySelector("#guardian-admin-message");
      button.disabled = true;
      const { error } = await supabase.rpc(
        "admin_resolve_guardian_link_to_player",
        {
          target_request_id: button.dataset.requestId,
          approve_request: true,
        },
      );
      if (error) {
        console.error("Player guardian link approval failed:", error.message);
        if (status) {
          status.textContent = `Could not link player profile: ${error.message}`;
        }
        button.disabled = false;
        return;
      }
      if (status) status.textContent = "Guardian linked to junior player profile.";
      window.dispatchEvent(new CustomEvent("member-profile-updated"));
    });
  });
}

export function connectMarkSessionsControls(supabase, onChange = () => {}) {
  document
    .querySelectorAll("[data-coach-source-index]")
    .forEach((button) => {
      const sourceIndex = Number(button.dataset.coachSourceIndex);
      const source = coachSessionSources[sourceIndex];
      if (!source) return;
      const statusId = `#sync-coach-sessions-status-${sourceIndex}`;
      const setStatus = (message, state = "progress") => {
        const status = document.querySelector(statusId);
        if (!status) return;
        status.textContent = message;
        status.dataset.state = state;
        status.hidden = !message;
      };

      button.addEventListener("click", async () => {
        const originalLabel = button.textContent.trim();
        button.disabled = true;
        button.textContent = `Updating ${source.label}…`;
        setStatus(`Reading ${source.label} spreadsheet.`);
        try {
          const result = await syncCoachSessions(supabase, source, (message) => {
            setStatus(message);
          });
          try {
            await loadCoachSessionPages(supabase, { force: true });
          } catch (refreshError) {
            console.error("Coach session tabs could not be refreshed:", refreshError);
          }
          const skippedNote = result.skipped.length
            ? ` Skipped ${result.skipped.length} incomplete tab${result.skipped.length === 1 ? "" : "s"}: ${result.skipped.map((entry) => entry.tabName).join(", ")}.`
            : "";
          const completionMessage = `Saved ${result.count.toLocaleString()} coach session${result.count === 1 ? "" : "s"} from ${result.totalTabs.toLocaleString()} spreadsheet tabs.${skippedNote} They now appear in the Racketball section after Racketball Night.`;
          await onChange();
          const refreshedStatus = document.querySelector(statusId);
          if (refreshedStatus) {
            refreshedStatus.textContent = completionMessage;
            refreshedStatus.dataset.state = result.skipped.length ? "warning" : "success";
            refreshedStatus.hidden = false;
          }
        } catch (error) {
          setStatus(
            `${source.label} update failed: ${error instanceof Error ? error.message : String(error)} Check that migrations 052 and 053 have been applied and the spreadsheet is shared with anyone with the link.`,
            "error",
          );
          console.error(`${source.label} sync failed:`, error);
        } finally {
          const currentButton =
            document.querySelector(`#sync-coach-sessions-button-${sourceIndex}`) || button;
          if (currentButton) {
            currentButton.disabled = false;
            currentButton.textContent = originalLabel;
          }
        }
      });
    });
}

export function connectStatsPageControls(supabase, onImportCompleted) {
  const importButton = document.querySelector("#import-stats-button");
  const status = document.querySelector("#import-stats-status");
  const rulesButton = document.querySelector("#sync-community-rules-button");
  const teamButton = document.querySelector("#update-team-stats-button");
  const rulesStatus = document.querySelector("#sync-community-rules-status");
  if (!importButton || !status) return;
  const setStatus = (message, state = "progress") => {
    status.textContent = message;
    status.dataset.state = state;
    status.hidden = !message;
  };
  const setRulesStatus = (message, state = "progress") => {
    if (!rulesStatus) return;
    rulesStatus.textContent = message;
    rulesStatus.dataset.state = state;
    rulesStatus.hidden = !message;
  };
  rulesButton?.addEventListener("click", async () => {
    const originalLabel = rulesButton.textContent.trim();
    rulesButton.disabled = true;
    importButton.disabled = true;
    if (teamButton) teamButton.disabled = true;
    rulesButton.textContent = "Updating rules…";
    setRulesStatus("Reading the points rules and title catalogue from the spreadsheet.");
    try {
      const result = await syncCommunityRulesFromSpreadsheet(supabase, (message) => {
        setRulesStatus(message);
      });
      resetStatsOverview();
      const completionMessage = `Synced Community Points rules and ${result.titleCount.toLocaleString()} titles; recalculated Community Points for ${result.playerCount.toLocaleString()} players.${result.sourceSeasonCount ? ` Competition sources registry applied (${result.sourceSeasonCount.toLocaleString()} seasons).` : ""}${result.playerRegistryResult ? ` Player registry synced (${Number(result.playerRegistryResult.player_count).toLocaleString()} players, ${Number(result.playerRegistryResult.alias_count).toLocaleString()} aliases, ${Number(result.playerRegistryResult.source_id_count).toLocaleString()} league IDs).` : ""}`;
      await onImportCompleted();
      const refreshedStatus = document.querySelector("#sync-community-rules-status");
      if (refreshedStatus) {
        refreshedStatus.textContent = completionMessage;
        refreshedStatus.dataset.state = "success";
        refreshedStatus.hidden = false;
      }
    } catch (error) {
      setRulesStatus(
        `Rules spreadsheet update failed: ${error instanceof Error ? error.message : String(error)}`,
        "error",
      );
      console.error("Community rules spreadsheet sync failed:", error);
    } finally {
      if (rulesButton.isConnected) {
        rulesButton.disabled = false;
        rulesButton.textContent = originalLabel;
      } else {
        const currentRulesButton = document.querySelector("#sync-community-rules-button");
        if (currentRulesButton) {
          currentRulesButton.disabled = false;
          currentRulesButton.textContent = originalLabel;
        }
      }
      if (importButton.isConnected) {
        importButton.disabled = false;
      } else {
        const currentImportButton = document.querySelector("#import-stats-button");
        if (currentImportButton) currentImportButton.disabled = false;
      }
      const currentTeamButton = document.querySelector("#update-team-stats-button");
      if (currentTeamButton) currentTeamButton.disabled = false;
    }
  });

  const refreshTeamStats = async () => {
    try {
      const { data: teamResult, error: teamError } =
        await supabase.functions.invoke("refresh-team-stats");
      const competitionResults = teamResult?.competitions;
      const requiredTeamCompetitions = ["main", "ladies"];
      const hasCompleteTeamResults =
        Array.isArray(competitionResults) &&
        requiredTeamCompetitions.every((competition) =>
          competitionResults.some((result) =>
            result.club_id === "lee" &&
            result.competition === competition &&
            typeof result.season === "string" &&
            Number.isFinite(Number(result.playerCount)) &&
            Number.isFinite(Number(result.matchCount))
          )
        );
      if (teamError || !hasCompleteTeamResults) {
        if (teamError) {
          console.error("Team stats refresh failed:", teamError.message);
          let detail = teamError.message;
          if (teamError.context instanceof Response) {
            const errorBody = await teamError.context.clone().json().catch(() => null);
            if (typeof errorBody?.error === "string") {
              detail = errorBody.error;
              if (Array.isArray(errorBody.saved) && errorBody.saved.length) {
                const savedLabel = errorBody.saved.map((item) =>
                  `${item.club_id === "abshot" ? "Abshot" : "Lee"} ${item.competition}: ${Number(item.playerCount).toLocaleString()} players`,
                ).join(", ");
                detail += ` Previously completed saves in this refresh: ${savedLabel}.`;
              }
            } else if (typeof errorBody?.message === "string") {
              detail = errorBody.message;
            }
          }
          return {
            success: false,
            message: `LeagueMaster scrape failed: ${detail}. Check that migrations 034 and 054 are applied and the latest refresh-team-stats Edge Function is deployed.`,
          };
        }
        console.error("Team stats refresh returned incomplete data:", teamResult);
        return {
          success: false,
          message: `LeagueMaster scrape returned incomplete data (${JSON.stringify(teamResult)}). Check that migrations 034 and 054 are applied and the latest refresh-team-stats Edge Function is deployed.`,
        };
      }
      const labels = { main: "Main", ladies: "Ladies" };
      const clubLabels = { lee: "Lee", abshot: "Abshot" };
      return {
        success: true,
        message: `Teams refreshed: ${competitionResults
          .map((item) =>
            `${clubLabels[item.club_id] || item.club_id || "Lee"} ${labels[item.competition] || item.competition} ${item.season} (${Number(item.playerCount).toLocaleString()} players, ${Number(item.matchCount).toLocaleString()} match records)`,
          )
          .join("; ")}.`,
      };
    } catch (error) {
      console.error("Team stats refresh failed:", error);
      return {
        success: false,
        message: `LeagueMaster scrape could not complete: ${error instanceof Error ? error.message : String(error)}. Check that migrations 034 and 054 are applied and the latest refresh-team-stats Edge Function is deployed.`,
      };
    }
  };

  teamButton?.addEventListener("click", async () => {
    const originalLabel = teamButton.textContent.trim();
    [importButton, rulesButton, teamButton].forEach((button) => {
      if (button) button.disabled = true;
    });
    teamButton.textContent = "Scraping LeagueMaster…";
    setStatus("Scraping Lee (Main/Ladies) and Abshot (Main) player results and match fixtures from LeagueMaster. This may take a few minutes; each competition is saved only after its complete scrape succeeds.");
    try {
      const result = await refreshTeamStats();
      if (result.success) resetStatsOverview();
      await onImportCompleted();
      const refreshedStatus = document.querySelector("#import-stats-status");
      if (refreshedStatus) {
        refreshedStatus.textContent = result.message;
        refreshedStatus.dataset.state = result.success ? "success" : "warning";
        refreshedStatus.hidden = false;
      }
    } finally {
      const currentButton =
        document.querySelector("#update-team-stats-button") || teamButton;
      if (currentButton) {
        currentButton.disabled = false;
        currentButton.textContent = originalLabel;
      }
    }
  });

  importButton.addEventListener("click", async () => {
    importButton.disabled = true;
    if (rulesButton) rulesButton.disabled = true;
    if (teamButton) teamButton.disabled = true;
    const originalButtonLabel = importButton.textContent.trim();
    importButton.textContent = "Reading spreadsheets…";
    setStatus("Reading the competition spreadsheets.");
    try {
      const result = await importCompetitionData(supabase, (message) => {
        importButton.textContent = "Saving spreadsheets…";
        setStatus(message);
      });
      const completionMessage = `Updated ${result.resultCount.toLocaleString()} results for ${result.playerCount.toLocaleString()} players from ${result.sheetCount} spreadsheet tabs.`;
      resetStatsOverview();
      importButton.textContent = "Refreshing page data…";
      setStatus(completionMessage);
      await onImportCompleted();
      const refreshedStatus = document.querySelector("#import-stats-status");
      if (refreshedStatus) {
        refreshedStatus.textContent = completionMessage;
        refreshedStatus.dataset.state = "success";
        refreshedStatus.hidden = false;
      }
    } catch (error) {
      setStatus(`Spreadsheet update failed: ${error instanceof Error ? error.message : String(error)}`, "error");
      console.error("Competition data update failed:", error);
    } finally {
      if (importButton.isConnected) {
        importButton.disabled = false;
        importButton.textContent = originalButtonLabel;
      } else {
        const currentButton = document.querySelector("#import-stats-button");
        if (currentButton) {
          currentButton.disabled = false;
          currentButton.textContent = originalButtonLabel;
        }
      }
      const currentRulesButton = document.querySelector("#sync-community-rules-button");
      if (currentRulesButton) currentRulesButton.disabled = false;
      const currentTeamButton = document.querySelector("#update-team-stats-button");
      if (currentTeamButton) currentTeamButton.disabled = false;
    }
  });
}
