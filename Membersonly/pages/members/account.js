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

async function renderPreferredPlayerName(supabase) {
  const { data: names, error } = await supabase.rpc(
    "community_list_player_profile_names",
  );
  if (error) {
    console.error("Merged player names load failed:", error.message);
    return {
      html: `<p class="member-error">Your merged player names could not be loaded: ${escapeHtml(error.message)}</p>`,
      error: true,
    };
  }
  if (!names || names.length < 2) return { html: "", error: false };
  return {
    html: `
      <form id="preferred-player-name-form" class="account-form">
        <label><span>Preferred name on your merged player profile</span>
          <select name="player_key">${names.map((name) =>
            `<option value="${escapeHtml(name.player_key)}" ${name.is_preferred ? "selected" : ""}>${escapeHtml(name.player_name)}${name.is_preferred ? " (current)" : ""}</option>`,
          ).join("")}</select>
        </label>
        <button class="button button-outline" type="submit">Save preferred name</button>
        <p class="account-form-status member-note" role="status" aria-live="polite"></p>
      </form>
    `,
    error: false,
  };
}

export async function renderMemberAccount(supabase, user, profile) {
  const [settingsResult, requestsResult, childrenResult, titlesResult] = await Promise.all([
    supabase.rpc("community_account_settings"),
    supabase.rpc("community_list_guardian_requests"),
    supabase.rpc("community_list_guardian_children"),
    supabase.rpc("community_my_titles"),
  ]);
  for (const [label, result] of [
    ["Account settings", settingsResult],
    ["Guardian requests", requestsResult],
    ["Guardian children", childrenResult],
    ["Community titles", titlesResult],
  ]) {
    if (result.error) console.error(`${label} load failed:`, result.error.message);
  }
  const settings = settingsResult.data?.[0];
  const preferredName = profile.player_key
    ? await renderPreferredPlayerName(supabase)
    : { html: "", error: false };
  const guardianRequests = requestsResult.data || [];
  const children = childrenResult.data || [];
  const titles = titlesResult.data || [];
  const selectedTitle = titles.find((title) => title.is_selected);
  const titlesPoints = titles.reduce(
    (total, title) => total + (title.awarded_at ? Number(title.community_points || 0) : 0),
    0,
  );
  const ownAvatarUrl = settings?.approved_avatar_path
    ? await getAvatarUrl(supabase, settings.approved_avatar_path)
    : null;
  await Promise.all(children.map(async (child) => {
    child.avatarUrl = child.approved_avatar_path
      ? await getAvatarUrl(supabase, child.approved_avatar_path)
      : null;
  }));
  const avatarStatus = (status) =>
    status === "pending"
      ? "Your latest avatar is waiting for moderator approval."
      : status === "rejected"
        ? "Your latest avatar was not approved. You can upload another image."
        : "Approved avatars are displayed beside your community posts.";

  return `
    <section class="member-page" aria-labelledby="member-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">MEMBERS AREA</p>
          <h1 id="member-title">Your account</h1>
          <p class="member-copy">Manage your sign-in, profile image, and any junior accounts linked to you.</p>
        </div>
      </header>

      <div class="member-grid account-grid">
        <section class="member-panel" aria-labelledby="profile-title">
          <div class="member-kicker">YOUR ACCOUNT</div>
          <h2 id="profile-title">Profile and privacy</h2>
          <p class="member-copy">Signed in as <strong>${escapeHtml(user.email)}</strong></p>
          <p class="member-copy">${profile.player_key ? "Your account is linked to your player profile." : "An administrator can link your account to your player profile."}</p>
          ${preferredName.html}
          <label class="sharing-choice profile-sharing">
            <input id="hide-name-setting" type="checkbox" ${profile.share_competition_stats ? "" : "checked"} />
            <span>Hide my name in competition stats shown to other members</span>
          </label>
          <p class="member-note">When checked, your name is anonymised in member stats.</p>
          <label class="sharing-choice profile-sharing">
            <input id="shout-email-setting" type="checkbox" ${settings?.shout_email_notifications ? "checked" : ""} ${settingsResult.error ? "disabled" : ""} />
            <span>Email me when someone leaves a message on my player profile</span>
          </label>
          <p class="member-note">This is off by default. Emails are sent only after email delivery has been configured by the site administrator.</p>
          <p id="member-message" class="member-note" role="status" aria-live="polite"></p>
        </section>

        <section class="member-panel" aria-labelledby="password-title">
          <div class="member-kicker">SIGN-IN SECURITY</div>
          <h2 id="password-title">Change password</h2>
          <form id="password-change-form" class="account-form">
            <label><span>New password</span><input name="password" type="password" minlength="8" autocomplete="new-password" required /></label>
            <label><span>Confirm new password</span><input name="confirm-password" type="password" minlength="8" autocomplete="new-password" required /></label>
            <button class="button button-primary" type="submit">Update password</button>
            <p class="account-form-status member-note" role="status" aria-live="polite"></p>
          </form>
        </section>

        <section class="member-panel account-titles-panel" aria-labelledby="account-titles-title">
          <div class="member-kicker">PLAYER PROFILE</div>
          <h2 id="account-titles-title">Your titles</h2>
          ${
            titlesResult.error
              ? '<p class="member-error">Your titles could not be loaded. Please check that migrations 041 and 042 have been applied.</p>'
              : profile.player_key || profile.role === "admin"
                ? `
                  <p class="member-copy">Titles are earned through your achievements and good deeds within the Squash community.</p>
                  <p class="member-note">Title Community Points: <strong>${escapeHtml(titlesPoints.toLocaleString())}</strong></p>
                  <form id="member-title-selection-form" class="account-form">
                    <label><span>Title shown on your player profile</span>
                      <select name="title_id">
                        <option value="">No title selected</option>
                        ${titles.map((title) => `<option value="${escapeHtml(title.title_id)}" ${selectedTitle?.title_id === title.title_id ? "selected" : ""}>${escapeHtml(title.title)} · Rank ${escapeHtml(title.rank)}</option>`).join("")}
                      </select>
                    </label>
                    <button class="button button-outline" type="submit" ${titles.length ? "" : "disabled"}>Save title</button>
                    <p class="account-form-status member-note" role="status" aria-live="polite"></p>
                  </form>
                  ${titles.length
                    ? `<ul class="account-request-list">${titles.map((title) => `<li><span><strong>${escapeHtml(title.title)}</strong><small>${title.awarded_at ? `Rank ${escapeHtml(title.rank)} · Unlocked ${escapeHtml(new Date(title.awarded_at).toLocaleDateString())}` : `Rank ${escapeHtml(title.rank)} · Unlocked for administrators`}</small></span><strong>${title.awarded_at ? `${escapeHtml(Number(title.community_points).toLocaleString())} CP` : "Admin access"}</strong></li>`).join("")}</ul>`
                    : ""}
                `
                : '<p class="member-note">A linked player profile is required to unlock and select titles.</p>'
          }
        </section>

        <section class="member-panel" aria-labelledby="avatar-title">
          <div class="member-kicker">COMMUNITY PROFILE</div>
          <h2 id="avatar-title">Profile avatar</h2>
          <div class="account-avatar-preview">
            ${ownAvatarUrl ? `<img src="${escapeHtml(ownAvatarUrl)}" alt="Your approved community avatar" />` : `<span aria-hidden="true">${escapeHtml(String(profile.display_name || user.email || "M").trim().slice(0, 1).toUpperCase())}</span>`}
          </div>
          <p class="member-copy">${escapeHtml(avatarStatus(settings?.avatar_status))}</p>
          <p class="member-note">Avatar uploads unlock at level 5 and are reviewed by an administrator or moderator before appearing.</p>
          ${
            settingsResult.error
              ? '<p class="member-error">Avatar settings could not be loaded. Please check that the latest account database update has been applied.</p>'
              : settings?.can_upload_avatar
                ? `<form class="avatar-upload-form account-form" data-avatar-user-id="${escapeHtml(user.id)}">
                     <label><span>Choose an image (JPEG, PNG, WebP or GIF; up to 5 MB)</span><input name="avatar" type="file" accept="image/jpeg,image/png,image/webp,image/gif" required /></label>
                     <button class="button button-outline" type="submit">Submit avatar for review</button>
                     <p class="account-form-status member-note" role="status" aria-live="polite"></p>
                   </form>`
                : `<p class="member-note">Your current level is ${escapeHtml(settings?.member_level ?? 1)}. A linked player account and level 5 are required for your own avatar upload.</p>`
          }
        </section>

        <section class="member-panel" aria-labelledby="guardian-title">
          <div class="member-kicker">JUNIOR ACCOUNT OVERSIGHT</div>
          <h2 id="guardian-title">Link a junior account</h2>
          <p class="member-copy">Send the junior account email to an administrator. The administrator verifies the request and links the accounts; the junior does not need to accept it.</p>
          <form id="guardian-request-form" class="account-form">
            <label><span>Junior account email</span><input name="junior-email" type="email" autocomplete="email" required /></label>
            <button class="button button-outline" type="submit">Request account link</button>
            <p class="account-form-status member-note" role="status" aria-live="polite"></p>
          </form>
          <h3 class="account-subheading">Your requests</h3>
          ${
            requestsResult.error
              ? '<p class="member-error">Your guardian requests could not be loaded.</p>'
              : `<ul class="account-request-list">${guardianRequests.map((request) => `<li><span>${escapeHtml(request.requested_junior_email)}</span><strong>${escapeHtml(request.status === "linked" ? `Linked to ${request.junior_name || "junior account"}` : request.status)}</strong></li>`).join("") || "<li>No link requests yet.</li>"}</ul>`
          }
        </section>

        <section class="member-panel guardian-children-panel" aria-labelledby="children-title">
          <div class="member-kicker">LINKED JUNIOR ACCOUNTS</div>
          <h2 id="children-title">Junior account controls</h2>
          ${
            childrenResult.error
              ? '<p class="member-error">Linked junior accounts could not be loaded. Please check the account database update.</p>'
              : children.length
                ? children.map((child) => `
                    <article class="guardian-child" data-junior-user-id="${escapeHtml(child.junior_user_id)}">
                      <div class="guardian-child-heading">
                        <div class="account-avatar-preview account-avatar-small">
                          ${child.avatarUrl ? `<img src="${escapeHtml(child.avatarUrl)}" alt="Approved avatar for ${escapeHtml(child.junior_name)}" />` : `<span aria-hidden="true">${escapeHtml(String(child.junior_name || "J").trim().slice(0, 1).toUpperCase())}</span>`}
                        </div>
                        <div><h3>${escapeHtml(child.junior_name)}</h3><p class="member-note">${child.player_linked ? `Player linked · Level ${escapeHtml(child.member_level)}` : "Player profile not linked yet"}</p></div>
                      </div>
                      <label class="sharing-choice">
                        <input class="junior-forum-toggle" type="checkbox" data-junior-user-id="${escapeHtml(child.junior_user_id)}" ${child.forum_enabled ? "checked" : ""} />
                        <span>Allow this junior to enter the community forum</span>
                      </label>
                      <p class="member-note junior-forum-status">Forum posts are always made from the junior's own account.</p>
                      <p class="member-note">${escapeHtml(child.avatar_status === "pending" ? "A new avatar is awaiting review." : child.avatar_status === "rejected" ? "The latest avatar was not approved." : "")}</p>
                      <form class="avatar-upload-form account-form" data-avatar-user-id="${escapeHtml(child.junior_user_id)}">
                        <label><span>Submit or replace this junior's avatar</span><input name="avatar" type="file" accept="image/jpeg,image/png,image/webp,image/gif" required /></label>
                        <button class="button button-outline" type="submit">Submit junior avatar</button>
                        <p class="account-form-status member-note" role="status" aria-live="polite"></p>
                      </form>
                    </article>
                  `).join("")
                : '<p class="member-copy">No junior accounts have been linked to your account yet. After an administrator approves a request, they will appear here.</p>'
          }
        </section>
      </div>
    </section>
  `;
}

export function connectMemberAccountControls(supabase, user) {
  const setFormMessage = (form, message, isError = false) => {
    const status = form.querySelector(".account-form-status");
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };
  const sharingSetting = document.querySelector("#hide-name-setting");
  document.querySelector("#preferred-player-name-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const button = form.querySelector('[type="submit"]');
    button.disabled = true;
    setFormMessage(form, "Updating your preferred name…");
    let result;
    try {
      result = await supabase.rpc("community_set_preferred_player_name", {
        target_key: form.elements.player_key.value,
      });
    } catch (requestError) {
      console.error("Preferred player name update failed:", requestError);
      setFormMessage(form, "Your preferred name could not be updated. Check your connection and try again.", true);
      button.disabled = false;
      return;
    }
    if (result.error) {
      console.error("Preferred player name update failed:", result.error.message);
      setFormMessage(form, `Your preferred name could not be updated: ${result.error.message}`, true);
      button.disabled = false;
      return;
    }
    setFormMessage(form, "Your preferred player name has been saved.");
    window.dispatchEvent(new CustomEvent("member-profile-updated"));
  });
  document.querySelector("#member-title-selection-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const button = form.querySelector('[type="submit"]');
    button.disabled = true;
    setFormMessage(form, "Saving your selected title…");
    let result;
    try {
      result = await supabase.rpc("community_set_selected_title", {
        target_title_id: form.elements.title_id.value || null,
      });
    } catch (requestError) {
      console.error("Selected title update failed:", requestError);
      setFormMessage(form, "Your selected title could not be saved. Check your connection and try again.", true);
      button.disabled = false;
      return;
    }
    if (result.error) {
      console.error("Selected title update failed:", result.error.message);
      setFormMessage(form, `Your selected title could not be saved: ${result.error.message}`, true);
      button.disabled = false;
      return;
    }
    setFormMessage(form, "Your selected title has been saved.");
    window.dispatchEvent(new CustomEvent("member-profile-updated"));
  });
  sharingSetting?.addEventListener("change", async (event) => {
    const checkbox = event.currentTarget;
    const { error } = await supabase
      .from("member_profiles")
      .update({ share_competition_stats: !checkbox.checked })
      .eq("user_id", user.id);

    if (error) {
      checkbox.checked = !checkbox.checked;
      document.querySelector("#member-message").textContent =
        "We couldn’t save your sharing choice. Please try again.";
      console.error("Sharing preference update failed:", error.message);
    } else {
      document.querySelector("#member-message").textContent =
        "Your sharing choice has been saved.";
    }
  });

  const shoutEmailSetting = document.querySelector("#shout-email-setting");
  shoutEmailSetting?.addEventListener("change", async (event) => {
    const checkbox = event.currentTarget;
    const { error } = await supabase.rpc(
      "community_set_shout_email_notifications",
      { enable_notifications: checkbox.checked },
    );

    if (error) {
      checkbox.checked = !checkbox.checked;
      document.querySelector("#member-message").textContent =
        "Your email notification preference could not be saved. Please try again.";
      console.error("Shout email preference update failed:", error.message);
    } else {
      document.querySelector("#member-message").textContent =
        "Your shout email preference has been saved.";
    }
  });

  document.querySelector("#password-change-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const values = new FormData(form);
    const password = values.get("password");
    if (password !== values.get("confirm-password")) {
      setFormMessage(form, "The passwords do not match.", true);
      return;
    }
    const button = form.querySelector('[type="submit"]');
    button.disabled = true;
    let error;
    try {
      ({ error } = await supabase.auth.updateUser({ password }));
    } catch (requestError) {
      console.error("Password update request failed:", requestError);
      setFormMessage(form, "Password could not be changed. Check your connection and try again.", true);
      button.disabled = false;
      return;
    }
    if (error) {
      console.error("Password update failed:", error.message);
      setFormMessage(form, `Password could not be changed: ${error.message}`, true);
      button.disabled = false;
      return;
    }
    form.reset();
    setFormMessage(form, "Your password has been updated.");
    button.disabled = false;
  });

  document.querySelector("#guardian-request-form")?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    const button = form.querySelector('[type="submit"]');
    button.disabled = true;
    let error;
    try {
      ({ error } = await supabase.rpc("community_request_guardian_link", {
        junior_email: new FormData(form).get("junior-email"),
      }));
    } catch (requestError) {
      console.error("Guardian link request failed:", requestError);
      setFormMessage(form, "Your request could not be sent. Check your connection and try again.", true);
      button.disabled = false;
      return;
    }
    if (error) {
      console.error("Guardian link request failed:", error.message);
      setFormMessage(form, `Your request could not be sent: ${error.message}`, true);
      button.disabled = false;
      return;
    }
    setFormMessage(form, "Request sent to the administrators for verification.");
    window.dispatchEvent(new CustomEvent("member-profile-updated"));
  });

  document.querySelectorAll(".junior-forum-toggle").forEach((checkbox) => {
    checkbox.addEventListener("change", async () => {
      const desiredState = checkbox.checked;
      checkbox.disabled = true;
      let error;
      try {
        ({ error } = await supabase.rpc("community_set_junior_forum_enabled", {
          target_junior_user_id: checkbox.dataset.juniorUserId,
          enable_forum: desiredState,
        }));
      } catch (requestError) {
        console.error("Junior forum access update failed:", requestError);
        checkbox.checked = !desiredState;
        const status = checkbox.closest(".guardian-child")?.querySelector(".junior-forum-status");
        if (status) status.textContent = "Forum access could not be updated. Check your connection and try again.";
        checkbox.disabled = false;
        return;
      }
      if (error) {
        console.error("Junior forum access update failed:", error.message);
        checkbox.checked = !desiredState;
        const status = checkbox.closest(".guardian-child")?.querySelector(".junior-forum-status");
        if (status) status.textContent = "Forum access could not be updated. Please try again.";
      }
      checkbox.disabled = false;
    });
  });

  document.querySelectorAll(".avatar-upload-form").forEach((form) => {
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const button = form.querySelector('[type="submit"]');
      const file = new FormData(form).get("avatar");
      const targetUserId = form.dataset.avatarUserId;
      const allowedTypes = new Set(["image/jpeg", "image/png", "image/webp", "image/gif"]);
      if (!(file instanceof File) || !allowedTypes.has(file.type) || file.size > 5 * 1024 * 1024) {
        setFormMessage(form, "Choose a JPEG, PNG, WebP or GIF image up to 5 MB.", true);
        return;
      }

      const extension = {
        "image/jpeg": "jpg",
        "image/png": "png",
        "image/webp": "webp",
        "image/gif": "gif",
      }[file.type];
      const objectPath = `${targetUserId}/${crypto.randomUUID()}.${extension}`;
      button.disabled = true;
      try {
        const { error: uploadError } = await supabase.storage
          .from("community-avatars")
          .upload(objectPath, file, {
            cacheControl: "3600",
            contentType: file.type,
            upsert: false,
          });
        if (uploadError) throw uploadError;
        const { error: submitError } = await supabase.rpc("community_submit_avatar", {
          target_user_id: targetUserId,
          target_object_path: objectPath,
        });
        if (submitError) {
          const { error: cleanupError } = await supabase.storage
            .from("community-avatars")
            .remove([objectPath]);
          if (cleanupError) console.error("Unsubmitted avatar cleanup failed:", cleanupError.message);
          throw submitError;
        }
        setFormMessage(form, "Image submitted. It will appear after a moderator approves it.");
        window.dispatchEvent(new CustomEvent("member-profile-updated"));
      } catch (error) {
        console.error("Avatar upload failed:", error.message);
        setFormMessage(form, `Avatar could not be submitted: ${error.message}`, true);
        button.disabled = false;
      }
    });
  });
}

