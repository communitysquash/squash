import { getAvatarUrl } from "./avatars.js";

function escapeHtml(value) {
  return String(value ?? "").replace(/[&<>"']/g, (character) => {
    const entities = {
      "&": "&amp;",
      "<": "&lt;",
      ">": "&gt;",
      '"': "&quot;",
      "'": "&#39;",
    };
    return entities[character];
  });
}

function initials(name) {
  return String(name || "Player")
    .trim()
    .split(/\s+/)
    .slice(0, 2)
    .map((part) => part[0] || "")
    .join("")
    .toUpperCase();
}

function formatNumber(value) {
  const number = Number(value ?? 0);
  return Number.isFinite(number) ? number.toLocaleString() : "0";
}

async function renderFriendCard(supabase, friend) {
  const avatarUrl = friend.approved_avatar_path
    ? await getAvatarUrl(supabase, friend.approved_avatar_path)
    : null;
  const profileLink = friend.profile_available && friend.player_key
    ? `<a class="friends-card-name" href="#player-profile" data-player-profile-key="${escapeHtml(friend.player_key)}">${escapeHtml(friend.friend_name)}</a>`
    : `<strong class="friends-card-name">${escapeHtml(friend.friend_name)}</strong>`;
  const profileHint = friend.profile_available
    ? `Community rank ${friend.member_rank ? `#${escapeHtml(friend.member_rank)}` : "not ranked"} · ${formatNumber(friend.total_points)} Community Points`
    : friend.friend_key
      ? "Player profile is private"
      : "No linked player profile";

  return `
    <article class="friends-card">
      <div class="friends-card-avatar">
        ${avatarUrl
          ? `<img src="${escapeHtml(avatarUrl)}" alt="" />`
          : `<span aria-hidden="true">${escapeHtml(initials(friend.friend_name))}</span>`}
      </div>
      <div class="friends-card-details">
        ${profileLink}
        <span class="friends-card-level">Level ${escapeHtml(friend.member_level)}</span>
        <span class="friends-card-points">${profileHint}</span>
      </div>
      <button
        class="button button-outline friends-remove"
        type="button"
        data-friend-key="${escapeHtml(friend.friend_key || "")}"
        data-friend-user-id="${escapeHtml(friend.friend_user_id || "")}"
        aria-label="Remove ${escapeHtml(friend.friend_name)} from friends"
      >Remove friend</button>
    </article>
  `;
}

async function renderIncomingFriendCard(supabase, friend) {
  const avatarUrl = friend.approved_avatar_path
    ? await getAvatarUrl(supabase, friend.approved_avatar_path)
    : null;
  const profileLink = friend.profile_available && friend.player_key
    ? `<a class="friends-card-name" href="#player-profile" data-player-profile-key="${escapeHtml(friend.player_key)}">${escapeHtml(friend.friend_name)}</a>`
    : `<strong class="friends-card-name">${escapeHtml(friend.friend_name)}</strong>`;
  const profileHint = friend.profile_available
    ? `Community rank ${friend.member_rank ? `#${escapeHtml(friend.member_rank)}` : "not ranked"} · ${formatNumber(friend.total_points)} Community Points`
    : friend.linked_player
      ? "Player profile is private"
      : "No linked player profile";

  return `
    <article class="friends-card">
      <div class="friends-card-avatar">
        ${avatarUrl
          ? `<img src="${escapeHtml(avatarUrl)}" alt="" />`
          : `<span aria-hidden="true">${escapeHtml(initials(friend.friend_name))}</span>`}
      </div>
      <div class="friends-card-details">
        ${profileLink}
        <span class="friends-card-level">Level ${escapeHtml(friend.member_level)}</span>
        <span class="friends-card-points">${profileHint}</span>
      </div>
      <span class="friends-card-added">Added you</span>
    </article>
  `;
}

export async function renderMemberFriends(supabase, profile) {
  const [outgoingResult, incomingResult] = await Promise.all([
    supabase.rpc("community_list_friends"),
    supabase.rpc("community_list_incoming_friends"),
  ]);
  if (outgoingResult.error) {
    console.error("Friends list load failed:", outgoingResult.error.message);
    return `
      <section class="member-panel">
        <p class="member-error">Your friends list could not be loaded. Please check that migration 016 has been applied.</p>
      </section>
    `;
  }

  const summary = outgoingResult.data || {};
  const friends = summary.friends || [];
  const cards = await Promise.all(
    friends.map((friend) => renderFriendCard(supabase, friend)),
  );
  let incomingCards = [];
  let incomingError = "";
  if (incomingResult.error) {
    console.error("Incoming friends list load failed:", incomingResult.error.message);
    incomingError = "People who have added you could not be loaded. Check that migration 028 has been applied.";
  } else {
    incomingCards = await Promise.all(
      (incomingResult.data || []).map((friend) =>
        renderIncomingFriendCard(supabase, friend),
      ),
    );
  }
  const friendsUsed = Number(summary.friends_used) || 0;
  const friendLimit = Number(summary.friend_limit) || 0;
  const isAdmin = profile?.role === "admin";
  const friendCapLabel = isAdmin ? "Unlimited" : `${friendsUsed} / ${friendLimit}`;

  return `
    <section class="member-page friends-page" aria-labelledby="friends-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">YOUR COMMUNITY</p>
          <h1 id="friends-title">Friends</h1>
          <p class="member-copy">${isAdmin ? "As an administrator, you can add as many players as you need." : "The players you have added to your friends list."}</p>
        </div>
        <div class="friends-cap" aria-label="${isAdmin ? "Unlimited friends" : `${friendsUsed} of ${friendLimit} friends used`}">
          <strong>${friendCapLabel}</strong>
          <span>${isAdmin ? "friend limit" : "friends"}</span>
        </div>
      </header>

      <section class="friends-list member-panel" aria-label="Your friends">
        ${cards.length
          ? cards.join("")
          : `<div class="friends-empty">
               <span class="stats-empty-mark" aria-hidden="true">＋</span>
               <h2>Your friends list is ready</h2>
               <p>Visit a player's profile in Stats and choose <strong>Add friend</strong> to see them here.</p>
             </div>`}
      </section>
      <section class="friends-incoming-section" aria-labelledby="friends-incoming-title">
        <div class="friends-incoming-heading">
          <div>
            <p class="member-eyebrow">YOUR COMMUNITY</p>
            <h2 id="friends-incoming-title">People who have friended you</h2>
            <p class="member-copy">Members who have added you to their friends list.</p>
          </div>
          <span class="stats-count">${incomingError ? "Unavailable" : `${incomingCards.length} ${incomingCards.length === 1 ? "person" : "people"}`}</span>
        </div>
        ${incomingError
          ? `<p class="member-error friends-incoming-error">${escapeHtml(incomingError)}</p>`
          : `<div class="friends-list member-panel" aria-label="People who have friended you">
              ${incomingCards.length
                ? incomingCards.join("")
                : `<div class="friends-empty">
                     <span class="stats-empty-mark" aria-hidden="true">♡</span>
                     <h2>No one has added you yet</h2>
                     <p>When another member adds you as a friend, they will appear here.</p>
                   </div>`}
            </div>`}
      </section>
      <p id="friends-action-status" class="member-note" role="status" aria-live="polite"></p>
    </section>
  `;
}

export function connectMemberFriendsControls(supabase, onChange) {
  const page = document.querySelector(".friends-page");
  if (!page) return;

  page.addEventListener("click", async (event) => {
    const button = event.target.closest(".friends-remove");
    if (!button) return;

    const status = page.querySelector("#friends-action-status");
    button.disabled = true;
    let error;
    try {
      ({ error } = button.dataset.friendKey
        ? await supabase.rpc("community_remove_friend_by_player_key", {
            target_player_key: button.dataset.friendKey,
          })
        : await supabase.rpc("community_remove_friend", {
            target_user_id: button.dataset.friendUserId,
          }));
    } catch (requestError) {
      console.error("Friend removal failed:", requestError);
      status.textContent = "Friend could not be removed. Check your connection and try again.";
      status.classList.add("member-error");
      button.disabled = false;
      return;
    }

    if (error) {
      console.error("Friend removal failed:", error.message);
      status.textContent = `Friend could not be removed: ${error.message}`;
      status.classList.add("member-error");
      button.disabled = false;
      return;
    }
    await onChange();
  });
}
