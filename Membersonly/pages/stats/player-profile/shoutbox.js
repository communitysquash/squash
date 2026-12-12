import { getAvatarUrl } from "../../members/avatars.js";
import { escapeHtml, formatPoints, getInitials } from "./utils.js";

async function renderShout(supabase, shout, canDelete) {
  const avatarUrl = shout.author_avatar_path
    ? await getAvatarUrl(supabase, shout.author_avatar_path)
    : null;
  const initials = getInitials(shout.author_name, "?");
  const date = new Date(shout.created_at);
  const dateLabel = Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
  return `
    <article class="profile-shout">
      <div class="profile-shout-avatar">
        ${avatarUrl ? `<img src="${escapeHtml(avatarUrl)}" alt="" />` : `<span aria-hidden="true">${escapeHtml(initials)}</span>`}
      </div>
      <div class="profile-shout-content">
        <header><strong>${escapeHtml(shout.author_name)}</strong><time datetime="${escapeHtml(shout.created_at)}">${escapeHtml(dateLabel)}</time></header>
        <p>${escapeHtml(shout.body).replace(/\r?\n/g, "<br>")}</p>
      </div>
      ${canDelete ? `<button class="button button-outline profile-shout-delete" type="button" data-shout-id="${escapeHtml(shout.shout_id)}" aria-label="Delete message by ${escapeHtml(shout.author_name)}">Delete</button>` : ""}
    </article>
  `;
}

/**
 * Renders the profile shout box section including messages and posting form.
 */
export async function renderShoutboxSection(supabase, profile, showAllShouts, isOwnPlayerProfile) {
  const shouts = await Promise.all(
    (profile.shouts || []).map((shout) =>
      renderShout(supabase, shout, profile.viewer_is_admin),
    ),
  );
  const shoutForm = profile.can_shout
    ? `
      <form class="profile-shout-form account-form">
        <label><span>Leave a message (up to 500 characters)</span><textarea name="body" rows="3" maxlength="500" required></textarea></label>
        <button class="button button-primary" type="submit" data-player-key="${escapeHtml(profile.player_key)}">Post message</button>
        <p class="account-form-status member-note" role="status" aria-live="polite"></p>
      </form>
    `
    : !isOwnPlayerProfile
      ? '<p class="member-note profile-shout-gate">Leaving profile messages requires a linked player profile at level 3.</p>'
      : "";

  return `
    <section class="member-panel profile-shoutbox" aria-labelledby="profile-shoutbox-title">
      <div class="member-kicker">COMMUNITY</div>
      <div class="profile-shoutbox-heading">
        <div>
          <h2 id="profile-shoutbox-title">Shout box</h2>
          <p class="member-copy">${formatPoints(profile.shout_count)} message${Number(profile.shout_count) === 1 ? "" : "s"}</p>
        </div>
        ${Number(profile.shout_count) > 5 && !showAllShouts ? '<button class="button button-outline profile-shout-history" type="button">View all messages</button>' : showAllShouts && Number(profile.shout_count) > 5 ? '<button class="button button-outline profile-shout-recent" type="button">Show latest 5</button>' : ""}
      </div>
      ${shouts.length ? `<div class="profile-shout-list">${shouts.join("")}</div>` : '<p class="member-copy">No messages yet.</p>'}
      ${shoutForm}
      <p id="profile-action-status" class="member-note" role="status" aria-live="polite"></p>
    </section>
  `;
}

export async function handleShoutDelete(supabase, deleteButton, setStatus, onChange) {
  deleteButton.disabled = true;
  let error;
  try {
    ({ error } = await supabase.rpc("admin_delete_profile_shout", {
      target_shout_id: deleteButton.dataset.shoutId,
    }));
  } catch (requestError) {
    console.error("Profile shout deletion failed:", requestError);
    setStatus(null, "Message could not be deleted. Check your connection and try again.", true);
    deleteButton.disabled = false;
    return;
  }
  if (error) {
    console.error("Profile shout deletion failed:", error.message);
    setStatus(null, `Message could not be deleted: ${error.message}`, true);
    deleteButton.disabled = false;
    return;
  }
  await onChange();
}

export async function handleShoutEmailRetry(supabase, retryButton, onChange) {
  retryButton.disabled = true;
  let error;
  try {
    ({ error } = await supabase.functions.invoke(
      "community-shout-notification",
      { body: { shout_id: retryButton.dataset.shoutId } },
    ));
  } catch (requestError) {
    error = requestError;
  }
  await onChange();
  const status = document.querySelector("#profile-action-status");
  if (status) {
    status.textContent = error
      ? "Your message remains posted, but its email notification could not be sent. Please contact the site administrator."
      : "The email notification was sent.";
    status.classList.toggle("member-error", Boolean(error));
  }
  if (error) console.error("Shout email notification retry failed:", error);
}

export async function handleShoutSubmit(supabase, form, setStatus, onChange) {
  const button = form.querySelector('[type="submit"]');
  const body = new FormData(form).get("body");
  button.disabled = true;
  let error;
  let shoutId;
  try {
    ({ data: shoutId, error } = await supabase.rpc("community_add_profile_shout", {
      target_player_key: button.dataset.playerKey,
      shout_body: body,
    }));
  } catch (requestError) {
    console.error("Profile shout failed:", requestError);
    setStatus(form, "Message could not be posted. Check your connection and try again.", true);
    button.disabled = false;
    return;
  }
  if (error) {
    console.error("Profile shout failed:", error.message);
    setStatus(form, `Message could not be posted: ${error.message}`, true);
    button.disabled = false;
    return;
  }
  let notificationError;
  try {
    ({ error: notificationError } = await supabase.functions.invoke(
      "community-shout-notification",
      { body: { shout_id: shoutId } },
    ));
  } catch (requestError) {
    notificationError = requestError;
  }
  if (notificationError) {
    console.error("Shout email notification delivery failed:", notificationError);
  }
  await onChange();
  if (notificationError) {
    const status = document.querySelector("#profile-action-status");
    if (status) {
      status.textContent =
        "Your message was posted, but its email notification could not be sent. ";
      const retryButton = document.createElement("button");
      retryButton.className = "button button-outline profile-shout-email-retry";
      retryButton.type = "button";
      retryButton.dataset.shoutId = shoutId;
      retryButton.textContent = "Retry email";
      status.append(retryButton);
      status.classList.add("member-error");
    }
  }
}
