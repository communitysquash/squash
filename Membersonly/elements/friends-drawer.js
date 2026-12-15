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
let chatLevel = null;
let chatLevelLoaded = false;
let chatDrafts = {};
let chatSendInFlight = false;
let groupChatCreateInFlight = false;
let canChat = null;
let drawerTab = "friends";
let groupChatId = null;
let groupChatName = "";
let groupChatMembers = [];
let canCreateGroupChat = null;
let lastUnreadTotal = 0;
let lastDirectUnread = 0;
let lastGroupUnread = 0;
let lastFriendsOnline = 0;

export function levelBadgeHtml(level) {
  const value = Number(level);
  if (!value) return "";
  const label = value > 99 ? "99" : String(value);
  return `<span class="level-badge" title="Level ${value}" aria-label="Level ${value}">${label}</span>`;
}

function chatDraftKey() {
  if (groupChatId) return `group:${groupChatId}`;
  if (chatPlayerKey) return `player:${chatPlayerKey}`;
  return chatUserId ? `user:${chatUserId}` : null;
}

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

function captureChatFocus() {
  const active = document.activeElement;
  if (
    !active ||
    !bodyElement?.contains(active) ||
    !active.matches(".friends-chat-form textarea")
  ) {
    return null;
  }
  return {
    start: active.selectionStart,
    end: active.selectionEnd,
    length: active.value.length,
  };
}

function restoreChatFocus(state) {
  if (!state) return;
  const textarea = bodyElement.querySelector(".friends-chat-form textarea");
  if (!textarea) return;
  textarea.focus();
  const textChanged = textarea.value.length !== state.length;
  const end = textChanged
    ? textarea.value.length
    : (state.end ?? textarea.value.length);
  const start = textChanged ? end : (state.start ?? end);
  try {
    textarea.setSelectionRange(start, end);
  } catch {
    // Selection ranges are unavailable for some input types; ignore.
  }
}

function restoreChatChrome(
  focusState,
  preserveScroll,
  wasNearBottom,
  prevScrollTop,
  prevScrollHeight,
) {
  const draftKey = chatDraftKey();
  const draftTextarea = bodyElement.querySelector(".friends-chat-form textarea");
  if (draftTextarea && draftKey && chatDrafts[draftKey]) {
    draftTextarea.value = chatDrafts[draftKey];
  }
  restoreChatFocus(focusState);

  const scroller = bodyElement.querySelector(".friends-chat-messages");
  if (scroller) {
    if (!preserveScroll || wasNearBottom) {
      scroller.scrollTop = scroller.scrollHeight;
    } else if (prevScrollHeight) {
      scroller.scrollTop = Math.max(
        0,
        scroller.scrollHeight - (prevScrollHeight - prevScrollTop),
      );
    }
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
      (active.tagName === "INPUT" || active.tagName === "SELECT")
    ) {
      return;
    }
    if (groupChatId) {
      await renderGroupChat(supabase, { preserveScroll: true });
    } else if (chatUserId || chatPlayerKey) {
      await renderChat(supabase, { preserveScroll: true });
    } else if (drawerTab === "groupChats") {
      await renderGroupChats(supabase);
    } else if (drawerTab === "groupChatCreate") {
      await renderGroupChatCreate(supabase);
    } else {
      await renderFriendList(supabase);
    }
    refreshFriendsBadges(supabase);
  }, 5000);
}

function drawerTabsHtml() {
  return `
    <nav class="forum-tabs" aria-label="Drawer sections">
      <button type="button" class="forum-tab${drawerTab === "friends" ? " is-active" : ""}" data-drawer-tab="friends">Friends</button>
      <button type="button" class="forum-tab${drawerTab === "groupChats" || drawerTab === "groupChatCreate" ? " is-active" : ""}" data-drawer-tab="groupChats">Group chats${lastGroupUnread > 0 ? ` <span class="friends-unread-badge">${lastGroupUnread > 99 ? "99+" : lastGroupUnread}</span>` : ""}</button>
    </nav>`;
}

async function renderFriendList(supabase) {
  let friends = [];
  try {
    friends = (await rpcData(supabase, "community_friends_with_presence")) || [];
  } catch (error) {
    console.error("Friends drawer load failed:", error.message);
    bodyElement.innerHTML = `<p class="member-error">Friends could not be loaded. Please check that migration 096 has been applied.</p>`;
    return;
  }

  let incoming = [];
  try {
    const incomingRows = await rpcData(
      supabase,
      "community_list_incoming_friends",
    );
    incoming = Array.isArray(incomingRows)
      ? incomingRows
      : incomingRows
        ? [incomingRows]
        : [];
  } catch {
    incoming = [];
  }

  if (!friends.length) {
    bodyElement.innerHTML = `
      ${drawerTabsHtml()}
      <p class="member-copy">No friends yet. Add friends from their player profiles, and they will appear here.</p>
      `;
    return;
  }

  const rowHtml = (friend) => {
    const nameHtml = friend.friend_user_id || friend.friend_key
      ? `<button type="button" class="friends-drawer-name" data-chat-name-link data-chat-user="${escapeHtml(friend.friend_user_id || "")}" data-chat-player="${escapeHtml(friend.friend_user_id ? "" : friend.friend_key || "")}" data-chat-player-key="${escapeHtml(friend.player_key || friend.friend_key || "")}" data-chat-name="${escapeHtml(friend.friend_name)}" data-chat-level="${escapeHtml(friend.level ?? "")}">${escapeHtml(friend.friend_name)}</button>`
      : `<span class="friends-drawer-name">${escapeHtml(friend.friend_name)}</span>`;
    return `
    <li class="friends-drawer-row${friend.online ? " is-online" : ""}">
      <span class="friends-presence-dot" aria-hidden="true"></span>
      ${nameHtml}
      ${levelBadgeHtml(friend.level)}
      ${Number(friend.unread_count) > 0 ? `<span class="friends-unread-badge">${escapeHtml(Number(friend.unread_count) > 99 ? "99+" : friend.unread_count)}</span>` : ""}
      ${
        friend.friend_user_id
          ? `<button type="button" class="button friends-chat-button" data-chat-user="${escapeHtml(friend.friend_user_id)}" data-chat-player-key="${escapeHtml(friend.player_key || "")}" data-chat-name="${escapeHtml(friend.friend_name)}" data-chat-level="${escapeHtml(friend.level ?? "")}">Chat</button>`
          : friend.friend_key
            ? `<button type="button" class="button friends-chat-button" data-chat-player="${escapeHtml(friend.friend_key)}" data-chat-name="${escapeHtml(friend.friend_name)}" data-chat-level="${escapeHtml(friend.level ?? "")}">Chat</button>`
            : ""
      }
      ${friend.friend_user_id || friend.friend_key ? `<button type="button" class="friends-remove-inline" data-friend-remove-user="${escapeHtml(friend.friend_user_id || "")}" data-friend-remove-key="${escapeHtml(friend.friend_user_id ? "" : friend.friend_key || "")}" aria-label="Remove ${escapeHtml(friend.friend_name)} from friends">×</button>` : ""}
    </li>`;
  };

  const byUnreadFirst = (a, b) =>
    Number(Number(b.unread_count) > 0) - Number(Number(a.unread_count) > 0);
  const online = friends.filter((friend) => friend.online).sort(byUnreadFirst);
  const offline = friends
    .filter((friend) => !friend.online)
    .sort(byUnreadFirst);

  bodyElement.innerHTML = `
    ${drawerTabsHtml()}
    ${online.length ? `<h3 class="friends-drawer-heading">Online</h3><ul class="friends-drawer-list">${online.map(rowHtml).join("")}</ul>` : ""}
    ${offline.length ? `<h3 class="friends-drawer-heading">Offline</h3><ul class="friends-drawer-list">${offline.map(rowHtml).join("")}</ul>` : ""}
    ${!online.length ? `<p class="member-note">No friends are online right now — they're listed below as they come and go.</p>` : ""}
    ${incoming.length ? `<h3 class="friends-drawer-heading">People who have friended you</h3><ul class="friends-drawer-list">${incoming.map((person) => `
      <li class="friends-drawer-row">
        <span class="friends-presence-dot" aria-hidden="true"></span>
        ${person.profile_available && person.player_key ? `<button type="button" class="friends-drawer-name" data-player-profile-key="${escapeHtml(person.player_key)}">${escapeHtml(person.friend_name)}</button>` : `<span class="friends-drawer-name">${escapeHtml(person.friend_name)}</span>`}
        ${levelBadgeHtml(person.member_level)}
      </li>`).join("")}</ul>` : ""}
  `;
}

function groupChatLabel(chat) {
  if (chat.name) return chat.name;
  const names = (chat.member_names || []).filter(Boolean);
  return names.length ? names.join(", ") : "Group chat";
}

async function loadCanCreateGroupChat(supabase) {
  if (canCreateGroupChat === null) {
    try {
      canCreateGroupChat =
        (await rpcData(supabase, "community_can_use", {
          ability: "create_group_chat",
        })) === true;
    } catch {
      canCreateGroupChat = false;
    }
  }
  return canCreateGroupChat;
}

async function renderGroupChats(supabase) {
  let chats = [];
  try {
    chats = (await rpcData(supabase, "community_list_my_group_chats")) || [];
  } catch (error) {
    console.error("Group chats load failed:", error.message);
    bodyElement.innerHTML = `
      ${drawerTabsHtml()}
      <p class="member-error">Group chats could not be loaded. Please check that migration 086 has been applied.</p>`;
    return;
  }
  const allowed = await loadCanCreateGroupChat(supabase);

  bodyElement.innerHTML = `
    ${drawerTabsHtml()}
    ${
      allowed
        ? `<button type="button" class="button button-primary" data-group-chat-new>New group chat</button>`
        : `<p class="member-note">Creating group chats unlocks at level 8. You can still read and reply in chats you are added to.</p>`
    }
    ${
      chats.length
        ? `<ul class="friends-drawer-list">${chats
            .map(
              (chat) => `
                <li class="friends-drawer-row group-chat-row">
                  <span class="friends-presence-dot" aria-hidden="true"></span>
                  <button type="button" class="friends-drawer-name group-chat-open" data-group-chat-open="${escapeHtml(chat.chat_id)}" data-group-chat-title="${escapeHtml(groupChatLabel(chat))}">
                    <span class="group-chat-title-text">${escapeHtml(groupChatLabel(chat))}</span>
                    ${chat.last_message_preview ? `<span class="group-chat-preview">${escapeHtml(chat.last_message_preview)}</span>` : ""}
                  </button>
                  ${Number(chat.unread_count) > 0 ? `<span class="friends-unread-badge">${escapeHtml(Number(chat.unread_count) > 99 ? "99+" : chat.unread_count)}</span>` : ""}
                </li>`,
            )
            .join("")}</ul>`
        : `<p class="member-copy">No group chats yet. Start one with a few friends above.</p>`
    }`;
}

async function renderGroupChatCreate(supabase) {
  let friends = [];
  try {
    friends =
      (await rpcData(supabase, "community_friends_with_presence")) || [];
  } catch (error) {
    console.error("Group chat friends load failed:", error.message);
  }
  const invitable = friends.filter((friend) => friend.friend_user_id);

  bodyElement.innerHTML = `
    <div class="friends-chat-head">
      <button type="button" class="button button-outline" data-group-chat-back>← Group chats</button>
      <strong>New group chat</strong>
    </div>
    <p class="member-note">Pick the friends to include. Anyone in the chat can add more people later.</p>
    <form id="group-chat-create-form" class="account-form">
      <label><span>Chat name (optional)</span><input name="name" type="text" maxlength="80" placeholder="e.g. Friday squash crew" /></label>
      <p class="member-copy">Include:</p>
      ${
        invitable.length
          ? invitable
              .map(
                (friend) => `
                  <label class="group-squad-option">
                    <input type="checkbox" name="members" value="${escapeHtml(friend.friend_user_id)}" />
                    ${escapeHtml(friend.friend_name)}
                  </label>`,
              )
              .join("")
          : `<p class="member-note">None of your friends have accounts yet, so there is nobody to add. Friends with accounts will appear here.</p>`
      }
      <p id="group-chat-create-status" class="member-note" role="status" aria-live="polite"></p>
      <button type="submit" class="button button-primary">Create group chat</button>
    </form>`;
}

async function renderGroupChat(supabase, { preserveScroll = false } = {}) {
  let focusState = captureChatFocus();
  const scrollElement = bodyElement.querySelector(".friends-chat-messages");
  const wasNearBottom = scrollElement
    ? scrollElement.scrollHeight - scrollElement.scrollTop - scrollElement.clientHeight < 80
    : true;
  const prevScrollTop = scrollElement ? scrollElement.scrollTop : 0;
  const prevScrollHeight = scrollElement ? scrollElement.scrollHeight : 0;

  let messages = [];
  let chat = null;
  try {
    const [messageRows, chatRows] = await Promise.all([
      rpcData(supabase, "community_group_chat_messages", {
        target_chat_id: groupChatId,
        limit_count: 100,
      }),
      rpcData(supabase, "community_list_my_group_chats"),
    ]);
    messages = messageRows || [];
    chat = (chatRows || []).find((row) => row.chat_id === groupChatId) || null;
  } catch (error) {
    console.error("Group chat load failed:", error.message);
    bodyElement.innerHTML = `<p class="member-error">This group chat could not be loaded.</p>`;
    return;
  }

  groupChatMembers = chat?.member_user_ids || [];

  let friends = [];
  try {
    friends =
      (await rpcData(supabase, "community_friends_with_presence")) || [];
  } catch {
    friends = [];
  }
  const addableFriends = friends.filter(
    (friend) =>
      friend.friend_user_id && !groupChatMembers.includes(friend.friend_user_id),
  );

  const title = chat?.name || groupChatName || groupChatLabel(chat || {});
  const memberNames = chat?.member_names || [];

  focusState = captureChatFocus() || focusState;

  bodyElement.innerHTML = `
    <div class="friends-chat-head">
      <button type="button" class="button button-outline" data-group-chat-back>← Group chats</button>
      <strong>${escapeHtml(title)}</strong>
    </div>
    ${memberNames.length ? `<p class="member-note">${escapeHtml(memberNames.join(", "))}</p>` : ""}
    <div class="friends-chat-messages">
      ${
        messages.length
          ? messages
              .map((message) => {
                const mine = message.sender_user_id === currentUserId;
                return `
                  <div class="friends-chat-message${mine ? " is-mine" : ""}">
                    ${mine ? "" : `<span class="friends-chat-sender">${message.sender_player_key ? `<button type="button" class="friends-chat-sender-link" data-player-profile-key="${escapeHtml(message.sender_player_key)}">${escapeHtml(message.sender_name || "Member")}</button>` : escapeHtml(message.sender_name || "Member")}${levelBadgeHtml(message.sender_level)}</span>`}
                    <p>${escapeHtml(message.body)}</p>
                    <time>${escapeHtml(formatTime(message.created_at))}</time>
                  </div>`;
              })
              .join("")
          : `<p class="member-note">No messages yet. Say hello below.</p>`
      }
    </div>
    <form id="friends-chat-form" class="friends-chat-form">
      <textarea name="body" rows="2" maxlength="5000" required placeholder="Message the group…" aria-label="Message the group"></textarea>
      <button type="submit" class="button button-primary">Send</button>
    </form>
    ${
      addableFriends.length
        ? `
          <form id="group-chat-add-form" class="account-form">
            <label>
              <span>Add a friend</span>
              <select name="target_user" required>
                <option value="">Choose a friend…</option>
                ${addableFriends
                  .map(
                    (friend) =>
                      `<option value="${escapeHtml(friend.friend_user_id)}">${escapeHtml(friend.friend_name)}</option>`,
                  )
                  .join("")}
              </select>
            </label>
            <button type="submit" class="button button-outline">Add to chat</button>
            <p class="message-form-status member-note" role="status" aria-live="polite"></p>
          </form>`
        : ""
    }`;

  restoreChatChrome(
    focusState,
    preserveScroll,
    wasNearBottom,
    prevScrollTop,
    prevScrollHeight,
  );

  if (!drawerElement.classList.contains("is-minimised")) {
    await rpcData(supabase, "community_mark_group_chat_read", {
      target_chat_id: groupChatId,
    }).catch(() => {});
    window.dispatchEvent(new CustomEvent("messages-read"));
    refreshFriendsBadges(supabase);
  }
}

async function renderChat(supabase, { preserveScroll = false } = {}) {
  let focusState = captureChatFocus();
  const scrollElement = bodyElement.querySelector(".friends-chat-messages");
  const wasNearBottom = scrollElement
    ? scrollElement.scrollHeight - scrollElement.scrollTop - scrollElement.clientHeight < 80
    : true;
  const prevScrollTop = scrollElement ? scrollElement.scrollTop : 0;
  const prevScrollHeight = scrollElement ? scrollElement.scrollHeight : 0;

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

  if (!chatLevelLoaded && (chatUserId || chatPlayerKey)) {
    try {
      const rows =
        (await rpcData(supabase, "community_friends_with_presence")) || [];
      const match = rows.find(
        (row) =>
          (chatUserId && row.friend_user_id === chatUserId) ||
          (chatPlayerKey &&
            (row.friend_key === chatPlayerKey || row.player_key === chatPlayerKey)),
      );
      chatLevel = match?.level ? Number(match.level) : null;
    } catch {
      chatLevel = null;
    }
    chatLevelLoaded = true;
  }

  focusState = captureChatFocus() || focusState;

  bodyElement.innerHTML = `
    <div class="friends-chat-head">
      <button type="button" class="button button-outline" data-chat-back>← Friends list</button>
      ${
        chatProfileKey
          ? `<button type="button" class="friends-chat-name-link" data-player-profile-key="${escapeHtml(chatProfileKey)}">${escapeHtml(chatName)}</button>`
          : `<strong>${escapeHtml(chatName)}</strong>`
      }${levelBadgeHtml(chatLevel)}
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

  restoreChatChrome(
    focusState,
    preserveScroll,
    wasNearBottom,
    prevScrollTop,
    prevScrollHeight,
  );

  if (!chatPlayerKey && !drawerElement.classList.contains("is-minimised")) {
    await rpcData(supabase, "community_mark_conversation_read", {
      target_user_id: chatUserId,
    }).catch(() => {});
    window.dispatchEvent(new CustomEvent("messages-read"));
    refreshFriendsBadges(supabase);
  }
}

async function openChat(supabase, { userId = null, playerKey = null, profileKey = null, name = "", level = null } = {}) {
  chatUserId = userId;
  chatPlayerKey = playerKey;
  chatProfileKey = profileKey || playerKey;
  chatName = name || "Member";
  chatLevel = level ? Number(level) : null;
  chatLevelLoaded = chatLevel !== null;
  await renderChat(supabase);
}

function resetDrawerToMainView() {
  chatUserId = null;
  chatPlayerKey = null;
  chatProfileKey = null;
  chatName = "";
  chatLevel = null;
  chatLevelLoaded = false;
  groupChatId = null;
  groupChatName = "";
  groupChatMembers = [];
  drawerTab = "friends";
}

function closeDrawer() {
  if (!drawerElement) return;
  drawerElement.hidden = true;
  stopPolling();
  applyUnreadBadges();
}

async function toggleDrawer(supabase) {
  if (!drawerElement) return;
  const opening = drawerElement.hidden;
  drawerElement.hidden = !opening;
  applyUnreadBadges();
  if (opening) {
    drawerElement.classList.remove("is-minimised");
    const minimiseButton = drawerElement.querySelector(".friends-drawer-minimise");
    if (minimiseButton) {
      minimiseButton.textContent = "−";
      minimiseButton.setAttribute("aria-expanded", "true");
      minimiseButton.setAttribute("aria-label", "Minimise friends list");
    }
    resetDrawerToMainView();
    await renderFriendList(supabase);
    startPolling(supabase);
  } else {
    stopPolling();
  }
  refreshFriendsBadges(supabase);
}

function applyUnreadBadges() {
  const drawerBadge = document.querySelector("#friends-drawer-unread");
  const buttonBadge = document.querySelector("#friends-unread-badge");
  const drawerButton = document.querySelector("#friends-drawer-button");
  const drawerOpen = Boolean(drawerElement && !drawerElement.hidden);
  const label = lastUnreadTotal > 99 ? "99+" : String(lastUnreadTotal);
  const directText = `${lastDirectUnread} unread chat${lastDirectUnread === 1 ? "" : "s"}`;
  const groupText = `${lastGroupUnread} unread group chat${lastGroupUnread === 1 ? "" : "s"}`;
  const breakdown =
    lastDirectUnread && lastGroupUnread
      ? `${directText}, ${groupText}`
      : lastGroupUnread
        ? groupText
        : directText;
  if (drawerBadge) {
    drawerBadge.hidden = !drawerOpen || lastUnreadTotal === 0;
    drawerBadge.textContent = label;
    drawerBadge.title = lastUnreadTotal ? breakdown : "";
  }
  if (buttonBadge) {
    buttonBadge.hidden = drawerOpen || lastUnreadTotal === 0;
    buttonBadge.textContent = label;
    buttonBadge.title = lastUnreadTotal ? breakdown : "";
  }
  const onlineSpan = document.querySelector("#friends-online-count");
  if (onlineSpan) {
    onlineSpan.hidden = lastFriendsOnline === 0;
    onlineSpan.textContent = `(${lastFriendsOnline})`;
  }
  if (drawerButton) {
    const summaryParts = [];
    if (lastUnreadTotal) summaryParts.push(breakdown);
    if (lastFriendsOnline) {
      summaryParts.push(
        `${lastFriendsOnline} friend${lastFriendsOnline === 1 ? "" : "s"} online`,
      );
    }
    drawerButton.title = summaryParts.length
      ? `Friends — ${summaryParts.join(", ")}`
      : "Friends";
    drawerButton.setAttribute(
      "aria-label",
      summaryParts.length
        ? `Open friends list, ${summaryParts.join(", ")}`
        : "Open friends list",
    );
  }
}

export async function refreshFriendsBadges(supabase) {
  if (!document.querySelector("#friends-unread-badge")) return;
  try {
    const friends = await rpcData(supabase, "community_friends_with_presence");
    lastFriendsOnline = (friends || []).filter((friend) => friend.online).length;
    let directUnread = (friends || []).reduce(
      (total, friend) => total + Number(friend.unread_count || 0),
      0,
    );
    let groupUnread = 0;
    try {
      const chats = await rpcData(supabase, "community_list_my_group_chats");
      groupUnread = (chats || []).reduce(
        (total, chat) => total + Number(chat.unread_count || 0),
        0,
      );
    } catch {
      // Group chats may not be migrated yet; friends total still shows.
    }
    lastDirectUnread = directUnread;
    lastGroupUnread = groupUnread;
    lastUnreadTotal = directUnread + groupUnread;
    applyUnreadBadges();
  } catch {
    lastDirectUnread = 0;
    lastGroupUnread = 0;
    lastUnreadTotal = 0;
    lastFriendsOnline = 0;
    applyUnreadBadges();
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
          <button type="button" class="friends-drawer-title-button" data-friends-minimise aria-expanded="true" aria-label="Minimise friends list">Friends list</button>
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

  drawerElement.addEventListener("keydown", (event) => {
    if (
      event.key === "Enter" &&
      !event.shiftKey &&
      event.target.matches(".friends-chat-form textarea")
    ) {
      event.preventDefault();
      event.target.closest("form")?.requestSubmit();
    }
  });

  drawerElement.addEventListener("input", (event) => {
    if (!event.target.matches(".friends-chat-form textarea")) return;
    const key = chatDraftKey();
    if (key) chatDrafts[key] = event.target.value;
  });

  drawerElement.addEventListener("click", async (event) => {
    const minimiseButton = event.target.closest("[data-friends-minimise]");
    if (minimiseButton) {
      const minimised = drawerElement.classList.toggle("is-minimised");
      applyUnreadBadges();
      const iconButton = drawerElement.querySelector(".friends-drawer-minimise");
      if (iconButton) {
        iconButton.textContent = minimised ? "+" : "−";
        iconButton.setAttribute("aria-expanded", String(!minimised));
        iconButton.setAttribute(
          "aria-label",
          minimised ? "Expand friends list" : "Minimise friends list",
        );
      }
      if (!minimised) {
        resetDrawerToMainView();
        await renderFriendList(supabase);
      }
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
    const drawerTabButton = event.target.closest("[data-drawer-tab]");
    if (drawerTabButton) {
      resetDrawerToMainView();
      if (drawerTabButton.dataset.drawerTab === "groupChats") {
        drawerTab = "groupChats";
        await renderGroupChats(supabase);
      } else {
        await renderFriendList(supabase);
      }
      return;
    }
    if (event.target.closest("[data-group-chat-new]")) {
      drawerTab = "groupChatCreate";
      await renderGroupChatCreate(supabase);
      return;
    }
    if (event.target.closest("[data-group-chat-back]")) {
      resetDrawerToMainView();
      drawerTab = "groupChats";
      await renderGroupChats(supabase);
      return;
    }
    const groupChatOpen = event.target.closest("[data-group-chat-open]");
    if (groupChatOpen) {
      groupChatId = groupChatOpen.dataset.groupChatOpen;
      groupChatName = groupChatOpen.dataset.groupChatTitle || "";
      drawerTab = "groupChats";
      await renderGroupChat(supabase);
      return;
    }
    if (event.target.closest("[data-chat-back]")) {
      resetDrawerToMainView();
      await renderFriendList(supabase);
      return;
    }
    const removeFriendButton = event.target.closest("[data-friend-remove-user]");
    if (removeFriendButton) {
      const { error } = removeFriendButton.dataset.friendRemoveKey
        ? await supabase.rpc("community_remove_friend_by_player_key", {
            target_player_key: removeFriendButton.dataset.friendRemoveKey,
          })
        : await supabase.rpc("community_remove_friend", {
            target_user_id: removeFriendButton.dataset.friendRemoveUser,
          });
      if (error) {
        alert(`Could not remove: ${error.message}`);
        return;
      }
      await renderFriendList(supabase);
      return;
    }
    const nameLink = event.target.closest("[data-chat-name-link]");
    if (nameLink) {
      await openChat(supabase, {
        userId: nameLink.dataset.chatUser || null,
        playerKey: nameLink.dataset.chatPlayer || null,
        profileKey: nameLink.dataset.chatPlayerKey || nameLink.dataset.chatPlayer || null,
        name: nameLink.dataset.chatName,
        level: nameLink.dataset.chatLevel || null,
      });
      return;
    }
    const chatButton = event.target.closest("[data-chat-user], [data-chat-player]");
    if (chatButton) {
      await openChat(supabase, {
        userId: chatButton.dataset.chatUser || null,
        playerKey: chatButton.dataset.chatPlayer || null,
        profileKey: chatButton.dataset.chatPlayerKey || chatButton.dataset.chatPlayer || null,
        name: chatButton.dataset.chatName,
        level: chatButton.dataset.chatLevel || null,
      });
    }
  });

  drawerElement.addEventListener("submit", async (event) => {
    const createForm = event.target.closest("#group-chat-create-form");
    if (createForm) {
      event.preventDefault();
      const formData = new FormData(createForm);
      const status = createForm.querySelector("#group-chat-create-status");
      const selected = [...createForm.querySelectorAll("input[name='members']:checked")].map(
        (input) => input.value,
      );
      if (!selected.length) {
        if (status) status.textContent = "Pick at least one friend to include.";
        return;
      }
      if (groupChatCreateInFlight) return;
      groupChatCreateInFlight = true;
      const submitButton = createForm.querySelector('[type="submit"]');
      if (submitButton) submitButton.disabled = true;
      try {
        const chatId = await rpcData(supabase, "community_create_group_chat", {
          member_user_ids: selected,
          chat_name: String(formData.get("name") || "").trim() || null,
        });
        groupChatId = chatId;
        groupChatName = String(formData.get("name") || "").trim();
        drawerTab = "groupChats";
        await renderGroupChat(supabase);
      } catch (error) {
        console.error("Group chat creation failed:", error.message);
        if (status) status.textContent = `Could not create: ${error.message}`;
      } finally {
        groupChatCreateInFlight = false;
        if (submitButton && submitButton.isConnected) {
          submitButton.disabled = false;
        }
      }
      return;
    }

    const addForm = event.target.closest("#group-chat-add-form");
    if (addForm) {
      event.preventDefault();
      const status = addForm.querySelector(".message-form-status");
      const targetUserId = String(new FormData(addForm).get("target_user") || "");
      if (!targetUserId || !groupChatId) return;
      const { error } = await supabase.rpc("community_add_group_chat_member", {
        target_chat_id: groupChatId,
        target_user_id: targetUserId,
      });
      if (error) {
        console.error("Group chat add member failed:", error.message);
        if (status) status.textContent = `Could not add: ${error.message}`;
        return;
      }
      if (status) status.textContent = "Member added.";
      await renderGroupChat(supabase);
      return;
    }

    const form = event.target.closest("#friends-chat-form");
    if (!form || (!chatUserId && !chatPlayerKey && !groupChatId)) return;
    event.preventDefault();
    if (chatSendInFlight) return;
    const textarea = form.querySelector("textarea[name='body']");
    const body = String(textarea?.value || "").trim();
    if (!body) return;
    chatSendInFlight = true;
    const submitButton = form.querySelector('[type="submit"]');
    if (submitButton) submitButton.disabled = true;
    if (textarea) textarea.disabled = true;
    try {
      const { error } = groupChatId
        ? await supabase.rpc("community_send_group_chat_message", {
            target_chat_id: groupChatId,
            message_body: body,
          })
        : chatPlayerKey
          ? await supabase.rpc("community_send_chat_message_to_player", {
              target_player_key: chatPlayerKey,
              message_subject: "Message",
              message_body: body,
            })
          : await supabase.rpc("community_send_chat_message", {
              recipient_user_id: chatUserId,
              message_subject: "Message",
              message_body: body,
            });
      if (error) throw error;
      const sentKey = chatDraftKey();
      if (sentKey) delete chatDrafts[sentKey];
      textarea.value = "";
      if (groupChatId) {
        await renderGroupChat(supabase);
      } else {
        await renderChat(supabase);
      }
      textarea.focus();
    } catch (error) {
      console.error("Chat send failed:", error.message);
      textarea?.setCustomValidity?.("");
      alert(`Could not send: ${error.message}`);
    } finally {
      chatSendInFlight = false;
      if (submitButton) submitButton.disabled = false;
      if (textarea && textarea.isConnected) textarea.disabled = false;
    }
  });
}

export function connectFriendsDrawerButton(supabase) {
  const button = document.querySelector("#friends-drawer-button");
  if (!button || button.dataset.connected) return;
  button.dataset.connected = "true";
  button.addEventListener("click", () => toggleDrawer(supabase));
  refreshFriendsBadges(supabase);
}
