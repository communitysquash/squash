import { escapeHtml } from "../../../shared/html.js";

let activeFolder = "inbox";

let pendingRecipient = null;

export function setPendingMessageRecipient(userId, name) {
  pendingRecipient = userId ? { userId, name: name || "Member" } : null;
}

async function rpcData(supabase, fn, args = {}) {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw error;
  return data;
}

function formatDateTime(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
}

function renderInboxMessage(message) {
  return `
    <details class="message-item${message.read_at ? "" : " is-unread"}${message.pinned_at ? " is-pinned" : ""}">
      <summary>
        <button type="button" class="button button-outline message-pin-button" data-message-pin="${escapeHtml(message.message_id)}" data-pinned="${message.pinned_at ? "true" : "false"}">${message.pinned_at ? "Unpin" : "Pin"}</button>
        <span class="message-item-heading">
          ${message.pinned_at ? `<span class="message-pinned-flag">Pinned</span>` : ""}
          <strong>${escapeHtml(message.kind === "system" ? "System" : message.sender_name || "Member")} · ${escapeHtml(message.subject)}</strong>
          <time>${escapeHtml(formatDateTime(message.created_at))}</time>
        </span>
      </summary>
      <p>${escapeHtml(message.body)}</p>
      ${message.link_page ? `<button type="button" class="button button-outline" data-page-id="${escapeHtml(message.link_page)}">${escapeHtml(message.link_label || "Open")}</button>` : ""}
      <button type="button" class="button button-outline message-delete-button" data-message-delete="${escapeHtml(message.message_id)}">Delete</button>
    </details>`;
}

function renderSentMessage(message) {
  return `
    <details class="message-item">
      <summary>
        <strong>To ${escapeHtml(message.recipient_name || "Member")} · ${escapeHtml(message.subject)}</strong>
        <time>${escapeHtml(formatDateTime(message.created_at))}</time>
      </summary>
      <p>${escapeHtml(message.body)}</p>
      <button type="button" class="button button-outline message-delete-button" data-message-delete="${escapeHtml(message.message_id)}">Delete</button>
    </details>`;
}

export async function renderMessagesPage(supabase) {
  let friends = [];
  let inbox = [];
  let sent = [];
  let canSendMessages = false;
  let recipientOptionsHtml = `<option value="">Choose a friend…</option>`;
  try {
    const [friendsResult, inboxRows, sentRows, canMessageResult] = await Promise.all([
      supabase.rpc("community_list_friends"),
      activeFolder === "inbox"
        ? rpcData(supabase, "community_list_my_messages", { limit_count: 50 })
        : Promise.resolve([]),
      activeFolder === "sent"
        ? rpcData(supabase, "community_list_my_sent_messages", { limit_count: 50 })
        : Promise.resolve([]),
      supabase.rpc("community_can_use", { ability: "private_messages" }),
    ]);
    if (!friendsResult.error) {
      friends = (friendsResult.data?.friends || []).filter(
        (friend) => friend.friend_user_id && friend.profile_available,
      );
    }
    inbox = inboxRows || [];
    sent = sentRows || [];
    canSendMessages = canMessageResult.data === true;
    const pending = pendingRecipient;
    pendingRecipient = null;
    const pendingInFriends = friends.some(
      (friend) => friend.friend_user_id === pending?.userId,
    );
    recipientOptionsHtml =
      `<option value="">Choose a friend…</option>` +
      (pending && !pendingInFriends
        ? `<option value="${escapeHtml(pending.userId)}" selected>${escapeHtml(pending.name)}</option>`
        : "") +
      friends
        .map(
          (friend) =>
            `<option value="${escapeHtml(friend.friend_user_id)}"${pending && friend.friend_user_id === pending.userId ? " selected" : ""}>${escapeHtml(friend.friend_name)}</option>`,
        )
        .join("");
  } catch (error) {
    console.error("Messages load failed:", error.message);
    return `
      <section class="member-page messages-page">
        <section class="member-panel">
          <h2>Messages</h2>
          <p class="member-error">Messages could not be loaded. Please check that migrations 071 and 072 have been applied, then try again.</p>
        </section>
      </section>
    `;
  }

  // Opening the inbox counts as reading it: clear the unread badge.
  if (activeFolder === "inbox") {
    rpcData(supabase, "community_mark_messages_read")
      .then(() => window.dispatchEvent(new CustomEvent("messages-read")))
      .catch(() => {});
  }

  const listHtml =
    activeFolder === "inbox"
      ? inbox.length
        ? inbox.map(renderInboxMessage).join("")
        : `<p class="member-copy">No messages yet. When someone messages you, or a group invites you, it will appear here.</p>`
      : sent.length
        ? sent.map(renderSentMessage).join("")
        : `<p class="member-copy">No sent messages yet. Use the form above to message a friend.</p>`;

  return `
    <section class="member-page messages-page">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">MESSAGE CENTRE</p>
          <h1>Messages</h1>
          <p class="member-copy">Private messages from other members, plus system messages about group invitations, applications and roles.</p>
        </div>
      </header>

      <div class="messages-layout">
        <section class="member-panel" aria-labelledby="messages-list-title">
          <nav class="forum-tabs" aria-label="Message folders">
            <button type="button" class="forum-tab${activeFolder === "inbox" ? " is-active" : ""}" data-messages-folder="inbox">Inbox</button>
            <button type="button" class="forum-tab${activeFolder === "sent" ? " is-active" : ""}" data-messages-folder="sent">Sent</button>
          </nav>
          <h2 id="messages-list-title" hidden>${activeFolder === "inbox" ? "Inbox" : "Sent"}</h2>
          <div class="message-list">${listHtml}</div>
        </section>

        <section class="member-panel" aria-labelledby="messages-compose-title">
          <div class="member-kicker">NEW MESSAGE</div>
          <h2 id="messages-compose-title">Message a friend</h2>
          ${
            canSendMessages
              ? `
                <form id="message-compose-form" class="account-form message-compose-form">
                  <label>
                    <span>To</span>
                    <select name="recipient" required>
                      ${recipientOptionsHtml}
                    </select>
                  </label>
                  <label>
                    <span>Subject</span>
                    <input name="subject" type="text" maxlength="120" required />
                  </label>
                  <label>
                    <span>Message</span>
                    <textarea name="body" rows="4" maxlength="5000" required></textarea>
                  </label>
                  <button type="submit" class="button button-primary">Send message</button>
                  <p class="message-form-status member-note" role="status" aria-live="polite"></p>
                </form>
                ${
                  friends.length || recipientOptionsHtml.includes("selected")
                    ? ""
                    : `<p class="member-note">You can message someone once they are on your friends list.</p>`
                }`
              : `<p class="member-copy">Private messaging unlocks at <strong>level 6</strong>. System messages (like group invitations) still reach you at any level.</p>`
          }
        </section>
      </div>
    </section>
  `;
}

export function connectMessagesControls(supabase, onChange = () => {}) {
  const page = document.querySelector(".messages-page");
  if (!page) return;

  page.addEventListener("click", async (event) => {
    const pinButton = event.target.closest("[data-message-pin]");
    if (pinButton) {
      event.preventDefault();
      const pinned = pinButton.dataset.pinned !== "true";
      const { error } = await supabase.rpc("community_set_message_pinned", {
        target_message_id: pinButton.dataset.messagePin,
        pinned,
      });
      if (error) {
        console.error("Message pin failed:", error.message);
        alert(`Could not ${pinned ? "pin" : "unpin"}: ${error.message}`);
        return;
      }
      const scrollY = window.scrollY;
      await onChange();
      window.scrollTo(0, scrollY);
      return;
    }

    const deleteButton = event.target.closest("[data-message-delete]");
    if (deleteButton) {
      if (!confirm("Delete this message? This cannot be undone.")) return;
      const { error } = await supabase.rpc("community_delete_my_message", {
        target_message_id: deleteButton.dataset.messageDelete,
      });
      if (error) {
        console.error("Message delete failed:", error.message);
        alert(`Could not delete: ${error.message}`);
        return;
      }
      window.dispatchEvent(new CustomEvent("messages-read"));
      await onChange();
      return;
    }

    const folderButton = event.target.closest("[data-messages-folder]");
    if (folderButton) {
      activeFolder = folderButton.dataset.messagesFolder === "sent" ? "sent" : "inbox";
      await onChange();
    }
  });

  const form = page.querySelector("#message-compose-form");
  form?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const status = form.querySelector(".message-form-status");
    const submitButton = form.querySelector('[type="submit"]');
    const data = new FormData(form);
    submitButton.disabled = true;
    if (status) {
      status.textContent = "";
      status.classList.remove("member-error");
    }
    try {
      const recipient = String(data.get("recipient") || "");
      const { error } = recipient.startsWith("player:")
        ? await supabase.rpc("community_send_private_message_to_player", {
            target_player_key: recipient.slice("player:".length),
            message_subject: String(data.get("subject") || ""),
            message_body: String(data.get("body") || ""),
          })
        : await supabase.rpc("community_send_private_message", {
            recipient_user_id: recipient,
            message_subject: String(data.get("subject") || ""),
            message_body: String(data.get("body") || ""),
          });
      if (error) throw error;
      activeFolder = "sent";
      await onChange();
      const refreshedForm = document.querySelector("#message-compose-form");
      const refreshedStatus = refreshedForm?.querySelector(".message-form-status");
      if (refreshedStatus) refreshedStatus.textContent = "Message sent.";
    } catch (error) {
      console.error("Private message send failed:", error.message);
      if (status) {
        status.textContent = `Could not send: ${error.message}`;
        status.classList.add("member-error");
      }
      submitButton.disabled = false;
    }
  });
}
