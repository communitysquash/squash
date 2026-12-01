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

function formatGuestbookDate(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
}

export function renderGuestbook() {
  return `
    <section class="guestbook-section" aria-labelledby="guestbook-title">
      <div class="guestbook-heading">
        <div>
          <p class="public-eyebrow">COMMUNITY NOTES</p>
          <h2 id="guestbook-title">Guest book</h2>
          <p class="guestbook-intro">
            Been part of the community, or just found us? Leave a hello, share
            what squash means to you, or welcome someone new.
          </p>
        </div>
        <span class="guestbook-mark" aria-hidden="true">01</span>
      </div>

      <form id="guestbook-form" class="guestbook-form">
        <p id="guestbook-account-note" class="guestbook-account-note" hidden></p>
        <label id="guestbook-name-field">
          <span>Your name</span>
          <input name="author_name" type="text" maxlength="60" autocomplete="name" required />
        </label>
        <label>
          <span>Your message</span>
          <textarea name="message" rows="4" maxlength="500" required placeholder="Write a friendly message…"></textarea>
        </label>
        <div class="guestbook-form-footer">
          <small>Messages are public. Please keep them friendly and don’t share private information.</small>
          <button class="guestbook-submit" type="submit" disabled>Sign the guest book <span aria-hidden="true">→</span></button>
        </div>
        <p id="guestbook-status" class="guestbook-status" role="status" aria-live="polite"></p>
      </form>

      <div id="guestbook-entries" class="guestbook-entries" aria-live="polite">
        <p class="guestbook-loading">Loading community messages…</p>
      </div>
    </section>
  `;
}

function renderEntries(entries, isAdmin) {
  if (!entries.length) {
    return `
      <div class="guestbook-empty">
        <span aria-hidden="true">✦</span>
        <p>Be the first to leave a note in the guest book.</p>
      </div>
    `;
  }

  return entries
    .map(
      (entry) => `
        <article class="guestbook-entry">
          <div class="guestbook-entry-top">
            <strong>${escapeHtml(entry.author_name)}</strong>
            <time datetime="${escapeHtml(entry.created_at)}">${escapeHtml(formatGuestbookDate(entry.created_at))}</time>
          </div>
          <p>${escapeHtml(entry.message)}</p>
          ${isAdmin ? `<button class="guestbook-delete" type="button" data-guestbook-delete="${escapeHtml(entry.entry_id)}">Delete message</button>` : ""}
        </article>
      `,
    )
    .join("");
}

export function connectGuestbook(supabase) {
  const form = document.querySelector("#guestbook-form");
  const entriesElement = document.querySelector("#guestbook-entries");
  const nameField = document.querySelector("#guestbook-name-field");
  const accountNote = document.querySelector("#guestbook-account-note");
  const status = document.querySelector("#guestbook-status");
  if (!form || !entriesElement || !nameField || !accountNote || !status) return;

  let isAdmin = false;
  const submitButton = form.querySelector('[type="submit"]');

  const loadEntries = async () => {
    const { data, error } = await supabase.rpc("community_guestbook_list", {
      limit_count: 50,
    });
    if (error) {
      console.error("Guest book messages could not be loaded:", error.message);
      entriesElement.innerHTML =
        '<p class="guestbook-error">Messages could not be loaded. Please ask the site administrator to check the guest-book database setup.</p>';
      return;
    }
    entriesElement.innerHTML = renderEntries(data || [], isAdmin);
  };

  const initializeAccount = async () => {
    const { data, error } = await supabase.auth.getSession();
    if (error) {
      console.error("Guest book sign-in status could not be checked:", error.message);
      status.textContent = "Your sign-in status could not be checked. Please refresh the page before signing.";
      submitButton.disabled = true;
      return;
    }

    const user = data.session?.user;
    if (!user) {
      submitButton.disabled = false;
      return;
    }

    const { data: profile, error: profileError } = await supabase
      .from("member_profiles")
      .select("display_name, role")
      .eq("user_id", user.id)
      .maybeSingle();
    if (profileError) {
      console.error("Guest book account details could not be loaded:", profileError.message);
      status.textContent = "Your account details could not be loaded. Please refresh the page before signing.";
      submitButton.disabled = true;
      return;
    }

    isAdmin = profile?.role === "admin";
    nameField.hidden = true;
    nameField.querySelector("input").required = false;
    accountNote.hidden = false;
    accountNote.textContent = `Signing as ${profile?.display_name || user.email?.split("@")[0] || "your account"}.`;
    submitButton.disabled = false;
  };

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    status.textContent = "";
    submitButton.disabled = true;
    submitButton.textContent = "Signing…";

    const formData = new FormData(form);
    const { error } = await supabase.rpc("community_guestbook_sign", {
      guest_name: String(formData.get("author_name") || "").trim(),
      message_text: String(formData.get("message") || "").trim(),
    });

    if (error) {
      console.error("Guest book message could not be saved:", error.message);
      status.textContent = "Your message could not be saved. Please try again; if the problem continues, the guest book may need a database update.";
    } else {
      form.reset();
      status.textContent = "Thanks for signing the guest book!";
      await loadEntries();
    }

    submitButton.disabled = false;
    submitButton.innerHTML = 'Sign the guest book <span aria-hidden="true">→</span>';
  });

  entriesElement.addEventListener("click", async (event) => {
    const deleteButton = event.target.closest("[data-guestbook-delete]");
    if (!deleteButton || !isAdmin) return;
    if (!window.confirm("Delete this guest book message?")) return;

    deleteButton.disabled = true;
    const { error } = await supabase.rpc("community_admin_delete_guestbook_entry", {
      target_entry_id: Number(deleteButton.dataset.guestbookDelete),
    });
    if (error) {
      console.error("Guest book message could not be deleted:", error.message);
      status.textContent = "The message could not be deleted. Please try again.";
      deleteButton.disabled = false;
      return;
    }

    status.textContent = "Message deleted.";
    await loadEntries();
  });

  void initializeAccount()
    .catch((error) => {
      console.error("Guest book account setup failed:", error);
      status.textContent = "The guest book could not verify your account. Please refresh the page and try again.";
      submitButton.disabled = true;
    })
    .then(loadEntries);
}
