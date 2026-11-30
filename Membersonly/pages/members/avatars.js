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

export async function getAvatarUrl(supabase, objectPath) {
  const { data, error } = await supabase.storage
    .from("community-avatars")
    .createSignedUrl(objectPath, 3600);
  if (error) {
    console.error("Approved avatar could not be loaded:", error.message);
    return null;
  }
  return data.signedUrl;
}

export async function renderAvatarReviewPanel(supabase) {
  const { data: avatars, error } = await supabase.rpc(
    "community_list_pending_avatars",
  );
  if (error) {
    console.error("Pending avatar review queue failed:", error.message);
    return `
      <section id="avatar-review-panel" class="member-panel admin-panel">
        <h2>Avatar review queue</h2>
        <p class="member-error">The avatar review queue could not load. Check that the account database update has been applied.</p>
      </section>
    `;
  }

  const items = await Promise.all(
    (avatars || []).map(async (avatar) => ({
      ...avatar,
      imageUrl: await getAvatarUrl(supabase, avatar.object_path),
    })),
  );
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
