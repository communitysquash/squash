import {
  escapeHtml,
  formatPoints,
  getCommunityTitleRankClass,
  getRankTierClass,
} from "./utils.js";
import { renderFriendsPanelShell } from "./friends-panel.js";
import { renderMergeButton, renderMergePanel } from "./merge-control.js";

function renderFriendActionControl(profile, isOwnPlayerProfile) {
  const viewerFriendLimit = profile.viewer_is_admin
    ? "unlimited"
    : profile.viewer_friend_limit;

  if (profile.is_friend) {
    return `<button class="button button-outline profile-friend-remove" type="button" data-player-key="${escapeHtml(profile.player_key)}">Remove friend</button>`;
  }
  if (profile.can_add_friend || profile.viewer_is_admin) {
    return `<button class="button button-outline profile-friend-add" type="button" data-player-key="${escapeHtml(profile.player_key)}">Add friend</button>`;
  }
  if (!isOwnPlayerProfile) {
    const note = !profile.viewer_can_add_friend
      ? "Adding friends requires a linked player profile and level 1."
      : `Friends list full (${escapeHtml(profile.viewer_friends_used)}/${escapeHtml(viewerFriendLimit)}). Your limit is your level × 2 + 5.`;
    return `<p class="member-note">${note}</p>`;
  }
  return "";
}

/**
 * Renders the profile hero header bar: avatar, identity, stats (with tappable FRIENDS toggle),
 * friend action button, admin merge control, and the collapsible friends panel.
 */
function formatPresenceLastSeen(value) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "";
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
  return dateLabel === todayLabel ? timeLabel : `${dateLabel} ${timeLabel}`;
}

export function renderProfileHero(profile, avatarUrl, isOwnPlayerProfile, selectedTitle = null, registeredClubs = [], playerGroups = [], canSendPrivateMessage = false, presenceOnline = null, presenceLastSeen = null) {
  const titleRankClass = getCommunityTitleRankClass(selectedTitle?.rank);
  const profileFriendLimit = profile.member_role === "Administrator"
    ? "unlimited"
    : profile.friend_limit;
  const friendControl = renderFriendActionControl(profile, isOwnPlayerProfile);
  const privateMessageButton =
    canSendPrivateMessage && !isOwnPlayerProfile && profile.player_key
      ? `<button type="button" class="button button-outline" data-page-id="messages" data-private-message-player="${escapeHtml(profile.player_key)}" data-private-message-name="${escapeHtml(profile.player_name || "")}">Send private message</button>`
      : "";
  const mergeButton = profile.viewer_is_admin ? renderMergeButton() : "";
  const mergePanel = profile.viewer_is_admin ? renderMergePanel(profile) : "";

  const friendsStatBlock = profile.is_member
    ? `
      <button
        type="button"
        class="player-profile-stat-toggle"
        aria-expanded="false"
        aria-controls="player-profile-friends-panel"
        data-player-key="${escapeHtml(profile.player_key)}"
      >
        <span class="player-profile-stat-label">
          FRIENDS
          <svg class="player-profile-stat-chevron" width="10" height="10" viewBox="0 0 12 12" fill="none" aria-hidden="true">
            <path d="M2.5 4.5L6 8L9.5 4.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" />
          </svg>
        </span>
        <strong>${escapeHtml(profile.friend_count)} / ${escapeHtml(profileFriendLimit)}</strong>
      </button>
    `
    : "";

  return `
    <header class="player-profile-hero member-panel">
      <div class="player-profile-avatar">
        ${avatarUrl ? `<img src="${escapeHtml(avatarUrl)}" alt="${escapeHtml(profile.player_name)}'s approved avatar" />` : '<span aria-label="No avatar uploaded">?</span>'}
      </div>
      <div class="player-profile-identity">
        <div class="player-profile-eyebrow">
          <p class="member-eyebrow">PLAYER PROFILE</p>
          ${presenceOnline === null ? "" : `<span class="player-presence ${presenceOnline ? "is-online" : "is-offline"}">${presenceOnline ? "Online" : "Offline"}</span>`}
          ${profile.viewer_is_admin && presenceLastSeen ? `<span class="player-presence-last-seen">Last online ${escapeHtml(formatPresenceLastSeen(presenceLastSeen))}</span>` : ""}
        </div>
        <h1 id="player-profile-title">${escapeHtml(profile.player_name)}</h1>
        ${selectedTitle?.title ? `<p class="player-profile-title community-title-badge ${titleRankClass}">${escapeHtml(selectedTitle.title)}</p>` : ""}
      </div>
      <div class="player-profile-stats">
        <div class="player-profile-groups"><span>GROUPS</span>${playerGroups.length ? playerGroups.map((group) => `<button type="button" data-group-profile-open="${escapeHtml(group.group_id)}">${escapeHtml(group.name)}</button>`).join("") : "<strong>—</strong>"}</div>
        <div class="player-profile-clubs"><span>CLUBS</span>${registeredClubs.length ? registeredClubs.map((club) => `<strong>${escapeHtml(club)}</strong>`).join("") : "<strong>—</strong>"}</div>
        <div><span>LEVEL</span><strong>${escapeHtml(profile.member_level)}</strong></div>
        <div><span>COMMUNITY POINTS</span><strong>${formatPoints(profile.total_points)}</strong></div>
        ${profile.player_rank === null || profile.player_rank === undefined ? "" : `<div class="${getRankTierClass(profile.player_rank)}"><span>COMMUNITY RANK</span><strong>#${escapeHtml(profile.player_rank)}</strong></div>`}
        ${friendsStatBlock}
      </div>
      ${profile.is_member ? renderFriendsPanelShell(profile.player_key, profile.friend_count) : ""}
      ${friendControl || mergeButton || privateMessageButton ? `<div class="player-profile-actions">${friendControl}${privateMessageButton}${mergeButton}</div>` : ""}
      ${mergePanel}
    </header>
  `;
}
