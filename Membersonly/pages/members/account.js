import { renderTitleConcepts } from "../../../Public/elements/title/title.js";
import { getAvatarUrl, renderAvatarReviewPanel } from "./avatars.js";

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

async function loadAdminControls(supabase) {
  const [membersResult, playersResult] = await Promise.all([
    supabase.rpc("admin_list_members"),
    supabase.rpc("admin_list_player_keys"),
  ]);

  if (membersResult.error || playersResult.error) {
    console.error(
      "Admin data load failed:",
      membersResult.error || playersResult.error,
    );
    return `
      <p class="member-error" role="status">
        Admin tools could not load. Check the database setup.
      </p>
    `;
  }

  const unmatchedMembers = membersResult.data.filter((member) => !member.player_key);
  const linkedPlayerKeys = new Set(
    membersResult.data
      .map((member) => member.player_key)
      .filter(Boolean),
  );
  const availablePlayers = playersResult.data.filter(
    (player) => !linkedPlayerKeys.has(player.player_key),
  );
  const playerOptions = availablePlayers
    .map(
      (player) => `
        <option value="${escapeHtml(player.player_key)}">
          ${escapeHtml(player.player_name)} (${escapeHtml(player.player_key)})
        </option>
      `,
    )
    .join("");

  const memberRows = unmatchedMembers
    .map((member) => {
      return `
        <tr>
          <td>${escapeHtml(member.email)}</td>
          <td>${member.share_competition_stats ? "Name shown" : "Anonymised"}</td>
          <td>Not linked</td>
          <td>
            <select
              class="member-player-select"
              data-user-id="${escapeHtml(member.user_id)}"
              aria-label="Choose player for ${escapeHtml(member.email)}"
            >
              <option value="">Choose a player</option>
              ${playerOptions}
            </select>
            <button
              class="button button-outline save-member-match"
              data-user-id="${escapeHtml(member.user_id)}"
              type="button"
            >Save match</button>
          </td>
        </tr>
      `;
    })
    .join("");

  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead>
          <tr>
            <th scope="col">Member email</th>
            <th scope="col">Sharing choice</th>
            <th scope="col">Linked player</th>
            <th scope="col">Match player</th>
          </tr>
        </thead>
        <tbody>${memberRows || `<tr><td colspan="4">${membersResult.data.length ? "All member accounts are linked to player profiles." : "No member accounts are waiting to be linked."}</td></tr>`}</tbody>
      </table>
    </div>
    <p id="admin-message" class="member-note" role="status" aria-live="polite"></p>
  `;
}

async function loadGuardianRequests(supabase) {
  const { data: requests, error } = await supabase.rpc(
    "admin_list_guardian_link_requests",
  );
  const { data: members, error: membersError } = await supabase.rpc(
    "admin_list_members",
  );
  if (error || membersError) {
    if (error) {
      console.error("Guardian link request RPC failed:", error);
    }
    if (membersError) {
      console.error("Admin member list RPC failed:", membersError);
    }
    const errors = [
      error && `Guardian request function: ${error.message} (${error.code || "no code"})`,
      membersError && `Member list function: ${membersError.message} (${membersError.code || "no code"})`,
    ].filter(Boolean);
    return `
      <p class="member-error">
        Guardian link requests could not be loaded. The guardian tools require migration
        009_account_guardians_avatars.sql and an administrator account. Database response:
        ${escapeHtml(errors.join(" · "))}
      </p>
    `;
  }

  const rows = (requests || []).map((request) => {
    const matches = (members || []).filter(
      (member) =>
        member.email?.toLowerCase() === request.requested_junior_email.toLowerCase(),
    );
    const options = matches
      .map(
        (member) =>
          `<option value="${escapeHtml(member.user_id)}">${escapeHtml(member.display_name)} (${escapeHtml(member.email)})</option>`,
      )
      .join("");
    return `
      <tr>
        <td>${escapeHtml(request.guardian_name)}<br><span class="member-note">${escapeHtml(request.guardian_email)}</span></td>
        <td>${escapeHtml(request.requested_junior_email)}</td>
        <td>
          ${
            matches.length
              ? `<select class="guardian-account-select" data-request-id="${escapeHtml(request.request_id)}" aria-label="Junior account for request from ${escapeHtml(request.guardian_name)}">
                   <option value="">Choose matching account</option>${options}
                 </select>
                 <button class="button button-outline guardian-request-approve" type="button" data-request-id="${escapeHtml(request.request_id)}">Link accounts</button>`
              : "No exact email match yet"
          }
          <button class="button button-outline guardian-request-decline" type="button" data-request-id="${escapeHtml(request.request_id)}">Decline</button>
        </td>
      </tr>
    `;
  });
  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead><tr><th scope="col">Parent account</th><th scope="col">Junior email</th><th scope="col">Admin action</th></tr></thead>
        <tbody>${rows.join("") || '<tr><td colspan="3">There are no pending guardian link requests.</td></tr>'}</tbody>
      </table>
    </div>
    <p id="guardian-admin-message" class="member-note" role="status" aria-live="polite"></p>
  `;
}

async function loadCommunityModeratorControls(supabase) {
  const { data: members, error } = await supabase.rpc(
    "admin_list_community_members",
  );
  if (error) {
    console.error("Community moderator list failed:", error.message);
    return `
      <p class="member-error" role="status">
        Community moderator controls could not load. Check that the community moderation database update has been applied.
      </p>
    `;
  }

  const rows = (members || [])
    .map(
      (member) => `
        <tr>
          <td>${escapeHtml(member.player_name)}</td>
          <td>Level ${escapeHtml(member.member_level)}</td>
          <td>${member.is_admin ? "Admin" : member.is_moderator ? "Moderator" : "Member"}</td>
          <td>
            ${
              member.is_admin
                ? "Administrators already have moderator powers."
                : `<button
                    class="button button-outline community-moderator-toggle"
                    data-user-id="${escapeHtml(member.user_id)}"
                    data-make-moderator="${member.is_moderator ? "false" : "true"}"
                    type="button"
                  >${member.is_moderator ? "Remove moderator" : "Make moderator"}</button>`
            }
          </td>
        </tr>
      `,
    )
    .join("");

  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead>
          <tr>
            <th scope="col">Linked player</th>
            <th scope="col">Site level</th>
            <th scope="col">Forum role</th>
            <th scope="col">Change role</th>
          </tr>
        </thead>
        <tbody>${rows || '<tr><td colspan="4">No linked member accounts are available yet.</td></tr>'}</tbody>
      </table>
    </div>
    <p id="community-moderator-message" class="member-note" role="status" aria-live="polite"></p>
  `;
}

export async function renderMemberAccount(supabase, user, profile) {
  const [settingsResult, requestsResult, childrenResult] = await Promise.all([
    supabase.rpc("community_account_settings"),
    supabase.rpc("community_list_guardian_requests"),
    supabase.rpc("community_list_guardian_children"),
  ]);
  for (const [label, result] of [
    ["Account settings", settingsResult],
    ["Guardian requests", requestsResult],
    ["Guardian children", childrenResult],
  ]) {
    if (result.error) console.error(`${label} load failed:`, result.error.message);
  }
  const settings = settingsResult.data?.[0];
  const guardianRequests = requestsResult.data || [];
  const children = childrenResult.data || [];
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

export async function renderAdminPage(supabase, profile) {
  if (profile.role !== "admin") {
    return `
      <section class="member-panel">
        <p class="member-error">You do not have permission to view this page.</p>
      </section>
    `;
  }

  return `
    <section class="member-page" aria-labelledby="admin-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">ACCOUNT ADMINISTRATION</p>
          <h1 id="admin-title">Admin</h1>
          <p class="member-copy">This tab is only shown to administrator accounts. Ordinary members can access the other tabs in Members and Stats.</p>
        </div>
      </header>

      <section class="member-panel admin-panel" aria-labelledby="member-link-title">
        <div class="member-kicker">MEMBER ACCOUNTS</div>
        <h2 id="member-link-title">Link accounts to player profiles</h2>
        <p class="member-copy">Connect a verified member account to their existing competition record.</p>
        ${await loadAdminControls(supabase)}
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
        <p class="member-copy">This first imports your spreadsheets, then separately scrapes the current season's player and match pages from Hampshire Squash LeagueMaster. The Teams summary and match records update only after the complete scrape succeeds. The refresh status below reports the player and match counts or explains why scraping failed; the scraper must be deployed separately from the database migrations.</p>
        <div>
          <button id="import-stats-button" class="button button-outline" type="button">
            Update from spreadsheets <span aria-hidden="true">↻</span>
          </button>
          <p id="import-stats-status" class="admin-import-status" role="status" aria-live="polite" hidden></p>
        </div>
      </section>

      <section class="member-panel admin-panel design-tests-panel" aria-labelledby="design-tests-title">
        <div class="member-kicker">BRAND EXPLORATION</div>
        <h2 id="design-tests-title">Design tests</h2>
        <p class="member-copy">Four Club wordmark variations plus the previous title design at position 3. The live title is the lime-accent Club design.</p>
        ${renderTitleConcepts()}
      </section>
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

export function connectAdminControls(supabase) {
  document.querySelectorAll(".save-member-match").forEach((button) => {
    button.addEventListener("click", async () => {
      const targetUserId = button.dataset.userId;
      const select = [...document.querySelectorAll(".member-player-select")].find(
        (item) => item.dataset.userId === targetUserId,
      );
      if (!select?.value) {
        document.querySelector("#admin-message").textContent =
          "Choose an available player before saving the match.";
        return;
      }
      const { error } = await supabase.rpc("admin_link_member", {
        target_user_id: targetUserId,
        target_player_key: select.value,
      });

      if (error) {
        document.querySelector("#admin-message").textContent =
          "Could not save that match. Please try again.";
        console.error("Member profile match failed:", error.message);
        return;
      }

      document.querySelector("#admin-message").textContent =
        "Player match saved.";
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
      const select = [...document.querySelectorAll(".guardian-account-select")].find(
        (item) => item.dataset.requestId === requestId,
      );
      if (approve && !select?.value) {
        document.querySelector("#guardian-admin-message").textContent =
          "Choose the matching junior account before linking.";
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
        document.querySelector("#guardian-admin-message").textContent =
          "The guardian request could not be resolved. Check your connection and try again.";
        button.disabled = false;
        return;
      }
      if (error) {
        console.error("Guardian link request resolution failed:", error.message);
        document.querySelector("#guardian-admin-message").textContent =
          "The guardian request could not be resolved. Please verify the account and try again.";
        button.disabled = false;
        return;
      }
      document.querySelector("#guardian-admin-message").textContent = approve
        ? "Guardian and junior accounts linked."
        : "Guardian link request declined.";
      window.dispatchEvent(new CustomEvent("member-profile-updated"));
    });
  });
}
