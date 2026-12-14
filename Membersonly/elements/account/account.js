export function renderMemberAccount(displayName, playerKey) {
  const safeName = displayName.replace(/[&<>"']/g, (character) => {
    const entities = {
      "&": "&amp;",
      "<": "&lt;",
      ">": "&gt;",
      '"': "&quot;",
      "'": "&#39;",
    };
    return entities[character];
  });

  return `
    <section class="account-card member-identity" aria-label="Signed-in account">
      <h2>Welcome, ${
        playerKey
          ? `<button class="account-name-button" type="button" data-player-profile-key="${playerKey}" title="Go to your player profile">${safeName}</button>`
          : `<button class="account-name-button" type="button" data-section-id="members" title="Go to your account profile">${safeName}</button>`
      }</h2>
      <button id="message-centre-button" class="message-centre-button" type="button" aria-label="Open messages" title="Messages">
        <span aria-hidden="true">✉</span>
        <span id="message-unread-badge" class="message-unread-badge" hidden></span>
      </button>
      <div id="message-centre-panel" class="message-centre-panel" hidden>
        <div class="message-centre-head">
          <strong>Messages</strong>
          <button type="button" class="message-centre-close" data-message-close aria-label="Close messages">×</button>
        </div>
        <form id="message-compose-form" class="account-form message-compose-form">
          <label>
            <span>To</span>
            <select name="recipient" required>
              <option value="">Choose a friend…</option>
            </select>
          </label>
          <label>
            <span>Subject</span>
            <input name="subject" type="text" maxlength="120" required />
          </label>
          <label>
            <span>Message</span>
            <textarea name="body" rows="3" maxlength="5000" required></textarea>
          </label>
          <button type="submit" class="button button-primary">Send message</button>
          <p class="message-form-status member-note" role="status" aria-live="polite"></p>
        </form>
        <div id="message-list" class="message-list">
          <p class="member-note">Loading messages…</p>
        </div>
      </div>
      <button id="logout-button" class="button button-outline button-full" type="button">
        Log out <span aria-hidden="true">↗</span>
      </button>
    </section>
  `;
}
