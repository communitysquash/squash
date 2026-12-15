import { escapeHtml } from "../../shared/html.js";

// Friends drawer: a non-modal panel sliding over the right side of the
// members area. Lists friends (online first, then offline, alphabetical
// within each group) and opens a WhatsApp-style private chat thread in
// the same drawer. Presence uses the 15-minute heartbeat window.

let drawerElement = null;
let bodyElement = null;
let pollTimer = null;
let currentUserId = null;
let chatUserId = null;
let chatPlayerKey = null;
let chatProfileKey = null;
let chatName = "";
let canChat = null;

function formatTime(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? ""
    : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
}

async function rpcData(supabase, fn, args = {}) {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw error;
  return data;
}

function stopPolling() {
  if (pollTimer) {
    clearInterval(pollTimer);
    pollTimer = null;
  }
}

function startPolling(supabase) {
  stopPolling();
  pollTimer = setInterval(async () => {
    if (drawerElement?.hidden) return;
    const active = document.activeElement;
    if (
      active &&
      drawerElement.contains(active) &&
      (active.tagName === "TEXTAREA" || active.tagName === "INPUT")
    ) {
      return;
    }
    if (chatUserId || chatPlayerKey) {
      await renderChat(supabase, { preserveScroll: true });
    } else {
      await renderFriendList(supabase);
    }
    refreshFriendsOnlineCount(supabase);
  }, 20000);
}

async function renderFriendList(supabase) {
  let friends = [];
  try {
    friends = (await rpcData(supabase, "community_friends_with_presence")) || [];
  } catch (error) {
    console.error("Friends drawer load failed:", error.message);
    bodyElement.innerHTML = `<p class="member-error">Friends could not be loaded. Please check that migration 077 has been applied.</p>`;
    return;
  }

  if (!friends.length) {
    bodyElement.innerHTML = `
      <p class="member-copy">No friends yet. Add friends from their player profiles, and they will appear here.</p>`;
    return;
  }

  const rowHtml = (friend) => `
    <li class="friends-drawer-row${friend.online ? " is-online" : ""}">
      <span class="friends-presence-dot" aria-hidden="true"></span>
      ${
        friend.profile_available && friend.player_key
          ? `<button type="button" class="friends-drawer-name" data-player-profile-key="${escapeHtml(friend.player_key)}">${escapeHtml(friend.friend_name)}</button>`
          : `<span class="friends-drawer-name">${escapeHtml(friend.friend_name)}</span>`
      }
      ${Number(friend.unread_count) > 0 ? `<span class="friends-unread-badge">${escapeHtml(Number(friend.unread_count) > 99 ? "99+" : friend.unread_count)}</span>` : ""}
      ${
        friend.friend_user_id
          ? `<button type="button" class="button button-outline friends-chat-button" data-chat-user="${escapeHtml(friend.friend_user_id)}" data-chat-player-key="${escapeHtml(friend.player_key || "")}" data-chat-name="${escapeHtml(friend.friend_name)}">Chat</button>`
          : friend.friend_key
            ? `<button type="button" class="button button-outline friends-chat-button" data-chat-player="${escapeHtml(friend.friend_key)}" data-chat-name="${escapeHtml(friend.friend_name)}">Chat</button>`
            : ""
      }
    </li>`;

  const online = friends.filter((friend) => friend.online);
  const offline = friends.filter((friend) => !friend.online);

  bodyElement.innerHTML = `
    ${online.length ? `<h3 class="friends-drawer-heading">Online</h3><ul class="friends-drawer-list">${online.map(rowHtml).join("")}</ul>` : ""}
    ${offline.length ? `<h3 class="friends-drawer-heading">Offline</h3><ul class="friends-drawer-list">${offline.map(rowHtml).join("")}</ul>` : ""}
    ${!online.length ? `<p class="member-note">No friends are online right now — they're listed below as they come and go.</p>` : ""}
  `;
}

async function renderChat(supabase, { preserveScroll = false } = {}) {
  const scrollElement = bodyElement.querySelector(".friends-chat-messages");
  const wasNearBottom = scrollElement
    ? scrollElement.scrollHeight - scrollElement.scrollTop - scrollElement.clientHeight < 80
    : true;

  let messages = [];
  try {
    messages =
      (await rpcData(
        supabase,
        chatPlayerKey
          ? "community_conversation_with_player"
          : "community_conversation_with",
        chatPlayerKey
          ? { target_player_key: chatPlayerKey, limit_count: 100 }
          : { target_user_id: chatUserId, limit_count: 100 },
      )) || [];
  } catch (error) {
    console.error("Conversation load failed:", error.message);
    bodyElement.innerHTML = `<p class="member-error">This conversation could not be loaded.</p>`;
    return;
  }

  if (canChat === null) {
    try {
      canChat =
        (await rpcData(supabase, "community_can_use", {
          ability: "private_messages",
        })) === true;
    } catch {
      canChat = false;
    }
  }

  bodyElement.innerHTML = `
    <div class="friends-chat-head">
      <button type="button" class="button button-outline" data-chat-back>← Friends list</button>
      ${
        chatProfileKey
          ? `<button type="button" class="friends-chat-name-link" data-player-profile-key="${escapeHtml(chatProfileKey)}">${escapeHtml(chatName)}</button>`
          : `<strong>${escapeHtml(chatName)}</strong>`
      }
    </div>
    <div class="friends-chat-messages">
      ${
        messages.length
          ? messages
              .map((message) => {
                const mine = message.sender_user_id === currentUserId;
                return `
                  <div class="friends-chat-message${mine ? " is-mine" : ""}">
                    <p>${escapeHtml(message.body)}</p>
                    <time>${escapeHtml(formatTime(message.created_at))}</time>
                  </div>`;
              })
              .join("")
          : `<p class="member-note">No messages yet. Say hello below.</p>`
      }
    </div>
    ${
      canChat
        ? `
          <form id="friends-chat-form" class="friends-chat-form">
            <textarea name="body" rows="2" maxlength="5000" required placeholder="Message ${escapeHtml(chatName)}…" aria-label="Message ${escapeHtml(chatName)}"></textarea>
            <button type="submit" class="button button-primary">Send</button>
          </form>`
        : `<p class="member-note">Private messaging unlocks at level 6.</p>`
    }
  `;

  const scroller = bodyElement.querySelector(".friends-chat-messages");
  if (scroller && (!preserveScroll || wasNearBottom)) {
    scroller.scrollTop = scroller.scrollHeight;
  }

  if (!chatPlayerKey && !drawerElement.classList.contains("is-minimised")) {
    await rpcData(supabase, "community_mark_conversation_read", {
      target_user_id: chatUserId,
    }).catch(() => {});
    window.dispatchEvent(new CustomEvent("messages-read"));
  }
}

async function openChat(supabase, { userId = null, playerKey = null, profileKey = null, name = "" } = {}) {
  chatUserId = userId;
  chatPlayerKey = playerKey;
  chatProfileKey = profileKey || playerKey;
  chatName = name || "Member";
  await renderChat(supabase);
}

function closeDrawer() {
  if (!drawerElement) return;
  drawerElement.hidden = true;
  stopPolling();
}

async function toggleDrawer(supabase) {
  if (!drawerElement) return;
  const opening = drawerElement.hidden;
  drawerElement.hidden = !opening;
  if (opening) {
    drawerElement.classList.remove("is-minimised");
    const minimiseButton = drawerElement.querySelector("[data-friends-minimise]");
    if (minimiseButton) {
      minimiseButton.textContent = "−";
      minimiseButton.setAttribute("aria-expanded", "true");
      minimiseButton.setAttribute("aria-label", "Minimise friends list");
    }
    if (chatUserId || chatPlayerKey) {
      await renderChat(supabase);
    } else {
      await renderFriendList(supabase);
    }
    startPolling(supabase);
  } else {
    stopPolling();
  }
  refreshFriendsOnlineCount(supabase);
}

export async function refreshFriendsOnlineCount(supabase) {
  const badge = document.querySelector("#friends-online-count");
  const drawerBadge = document.querySelector("#friends-drawer-unread");
  if (!badge) return;
  try {
    const friends = await rpcData(supabase, "community_friends_with_presence");
    const onlineCount = (friends || []).filter((friend) => friend.online).length;
    badge.hidden = onlineCount === 0;
    badge.textContent = onlineCount ? `${onlineCount} online` : "";
    if (drawerBadge) {
      const unreadTotal = (friends || []).reduce(
        (total, friend) => total + Number(friend.unread_count || 0),
        0,
      );
      drawerBadge.hidden = unreadTotal === 0;
      drawerBadge.textContent = unreadTotal > 99 ? "99+" : String(unreadTotal);
    }
  } catch {
    badge.hidden = true;
    if (drawerBadge) drawerBadge.hidden = true;
  }
}

export function initFriendsDrawer(supabase, userId) {
  currentUserId = userId;
  if (drawerElement) return;

  document.body.insertAdjacentHTML(
    "beforeend",
    `
    <aside id="friends-drawer" class="friends-drawer" hidden aria-label="Friends list">
      <header class="friends-drawer-header">
        <span class="friends-drawer-title">
          <strong>Friends list</strong>
          <span id="friends-drawer-unread" class="friends-unread-badge" hidden></span>
        </span>
        <span class="friends-drawer-actions">
          <button type="button" class="friends-drawer-minimise" data-friends-minimise aria-expanded="true" aria-label="Minimise friends list">−</button>
          <button type="button" class="friends-drawer-close" data-friends-close aria-label="Close friends list">×</button>
        </span>
      </header>
      <div id="friends-drawer-body" class="friends-drawer-body">
        <p class="member-note">Loading your friends…</p>
      </div>
    </aside>`,
  );
  drawerElement = document.querySelector("#friends-drawer");
  bodyElement = drawerElement.querySelector("#friends-drawer-body");

  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && drawerElement && !drawerElement.hidden) {
      closeDrawer();
    }
  });

  drawerElement.addEventListener("click", async (event) => {
    const minimiseButton = event.target.closest("[data-friends-minimise]");
    if (minimiseButton) {
      const minimised = drawerElement.classList.toggle("is-minimised");
      minimiseButton.textContent = minimised ? "+" : "−";
      minimiseButton.setAttribute("aria-expanded", String(!minimised));
      minimiseButton.setAttribute(
        "aria-label",
        minimised ? "Expand friends list" : "Minimise friends list",
      );
      return;
    }
    if (event.target.closest("[data-friends-close]")) {
      closeDrawer();
      return;
    }
    if (event.target.closest("[data-player-profile-key]")) {
      closeDrawer();
      return;
    }
    if (event.target.closest("[data-chat-back]")) {
      chatUserId = null;
      chatPlayerKey = null;
      chatProfileKey = null;
      chatName = "";
      await renderFriendList(supabase);
      return;
    }
    const chatButton = event.target.closest("[data-chat-user], [data-chat-player]");
    if (chatButton) {
      await openChat(supabase, {
        userId: chatButton.dataset.chatUser || null,
        playerKey: chatButton.dataset.chatPlayer || null,
        profileKey: chatButton.dataset.chatPlayerKey || chatButton.dataset.chatPlayer || null,
        name: chatButton.dataset.chatName,
      });
    }
  });

  drawerElement.addEventListener("submit", async (event) => {
    const form = event.target.closest("#friends-chat-form");
    if (!form || (!chatUserId && !chatPlayerKey)) return;
    event.preventDefault();
    const textarea = form.querySelector("textarea[name='body']");
    const body = String(textarea?.value || "").trim();
    if (!body) return;
    try {
      const { error } = chatPlayerKey
        ? await supabase.rpc("community_send_private_message_to_player", {
            target_player_key: chatPlayerKey,
            message_subject: "Message",
            message_body: body,
          })
        : await supabase.rpc("community_send_private_message", {
            recipient_user_id: chatUserId,
            message_subject: "Message",
            message_body: body,
          });
      if (error) throw error;
      textarea.value = "";
      await renderChat(supabase);
      textarea.focus();
    } catch (error) {
      console.error("Chat send failed:", error.message);
      textarea?.setCustomValidity?.("");
      alert(`Could not send: ${error.message}`);
    }
  });
}

export function connectFriendsDrawerButton(supabase) {
  const button = document.querySelector("#friends-drawer-button");
  if (!button || button.dataset.connected) return;
  button.dataset.connected = "true";
  button.addEventListener("click", () => toggleDrawer(supabase));
  refreshFriendsOnlineCount(supabase);
}
