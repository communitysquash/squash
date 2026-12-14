import { getAvatarUrl } from "../../members/avatars.js";
import { escapeHtml, getInitials } from "./utils.js";

/**
 * Renders the collapsible friends panel shell inside the profile header.
 * Content is lazy-loaded when the user taps the FRIENDS stat block.
 */
export function renderFriendsPanelShell(playerKey, friendCount) {
  return `
    <div
      id="player-profile-friends-panel"
      class="profile-friends-panel"
      data-player-key="${escapeHtml(playerKey)}"
      data-friend-count="${escapeHtml(friendCount)}"
      hidden
    >
      <div class="profile-friends-panel-inner"></div>
    </div>
  `;
}

async function renderFriendRow(supabase, friend) {
  const avatarUrl = friend.approved_avatar_path
    ? await getAvatarUrl(supabase, friend.approved_avatar_path)
    : null;
  const avatarMarkup = avatarUrl
    ? `<img src="${escapeHtml(avatarUrl)}" alt="" />`
    : `<span aria-hidden="true">${escapeHtml(getInitials(friend.friend_name))}</span>`;
  const rankLabel =
    friend.member_rank !== null && friend.member_rank !== undefined
      ? `Rank #${escapeHtml(friend.member_rank)}`
      : "Unranked";
  const levelLabel = `Level ${escapeHtml(friend.member_level ?? 1)}`;
  const metaText = friend.profile_available
    ? `${levelLabel} · ${rankLabel}`
    : `${levelLabel} · Private profile`;

  const innerContent = `
    <span class="profile-friends-avatar">${avatarMarkup}</span>
    <span class="profile-friends-info">
      <strong class="profile-friends-name">${escapeHtml(friend.friend_name)}</strong>
      <span class="profile-friends-meta">${metaText}</span>
    </span>
  `;

  if (friend.profile_available && friend.player_key) {
    return `
      <a
        class="profile-friends-item"
        href="#player-profile"
        data-player-profile-key="${escapeHtml(friend.player_key)}"
      >
        ${innerContent}
        <span class="profile-friends-chevron" aria-hidden="true">›</span>
      </a>
    `;
  }

  return `
    <div class="profile-friends-item profile-friends-item-static">
      ${innerContent}
    </div>
  `;
}

/**
 * Toggles the interactive friends panel and lazy-loads the player's friends on first open.
 */
export async function toggleProfileFriendsPanel(supabase, page, toggleButton) {
  const panel = page.querySelector("#player-profile-friends-panel");
  const inner = panel?.querySelector(".profile-friends-panel-inner");
  if (!panel || !inner) return;

  const isExpanded = toggleButton.getAttribute("aria-expanded") === "true";
  if (isExpanded) {
    toggleButton.setAttribute("aria-expanded", "false");
    panel.hidden = true;
    return;
  }

  toggleButton.setAttribute("aria-expanded", "true");
  panel.hidden = false;

  if (panel.dataset.loaded === "true" || panel.dataset.loading === "true") {
    return;
  }

  const playerKey = toggleButton.dataset.playerKey || panel.dataset.playerKey;
  if (!playerKey) return;

  panel.dataset.loading = "true";
  inner.innerHTML = `<p class="profile-friends-status">Loading friends…</p>`;

  let data;
  let friendedBy = [];
  let error;
  try {
    const [friendsResult, friendedByResult] = await Promise.all([
      supabase.rpc("community_player_friends", {
        target_player_key: playerKey,
      }),
      supabase.rpc("community_player_friended_by", {
        target_player_key: playerKey,
      }),
    ]);
    data = friendsResult.data;
    error = friendsResult.error;
    if (friendedByResult.error) {
      console.error(
        "Player friended-by list load failed:",
        friendedByResult.error.message,
      );
    } else {
      friendedBy = Array.isArray(friendedByResult.data)
        ? friendedByResult.data
        : [];
    }
  } catch (requestError) {
    error = requestError;
  }

  delete panel.dataset.loading;

  if (error) {
    console.error("Player friends list load failed:", error.message || error);
    inner.innerHTML = `<p class="profile-friends-status member-error">Friends list could not be loaded right now.</p>`;
    return;
  }

  const friends = Array.isArray(data) ? data : [];
  panel.dataset.loaded = "true";

  if (!friends.length && !friendedBy.length) {
    inner.innerHTML = `<p class="profile-friends-status">No friends added yet, and nobody has friended them yet.</p>`;
    return;
  }

  const [friendRows, friendedByRows] = await Promise.all([
    Promise.all(friends.map((friend) => renderFriendRow(supabase, friend))),
    Promise.all(friendedBy.map((friend) => renderFriendRow(supabase, friend))),
  ]);
  inner.innerHTML = `
    <h3 class="profile-friends-heading">Friends</h3>
    ${
      friendRows.length
        ? `<div class="profile-friends-list" role="list">${friendRows.join("")}</div>`
        : `<p class="profile-friends-status">No friends added yet.</p>`
    }
    <h3 class="profile-friends-heading">Friended by</h3>
    ${
      friendedByRows.length
        ? `<div class="profile-friends-list" role="list">${friendedByRows.join("")}</div>`
        : `<p class="profile-friends-status">Nobody has friended them yet.</p>`
    }`;
}
