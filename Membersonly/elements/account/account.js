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
      <div class="member-identity-actions">
        <button id="message-centre-button" class="message-centre-button" type="button" data-page-id="messages" aria-label="Open messages" title="Messages">
          <span aria-hidden="true">✉</span>
          <span id="message-unread-badge" class="message-unread-badge" hidden></span>
        </button>
        <button id="friends-drawer-button" class="friends-drawer-button" type="button" aria-label="Open friends list">Friends<span id="friends-online-count" class="friends-online-count" hidden></span><span id="friends-unread-badge" class="friends-unread-badge" hidden></span></button>
      </div>
      <div class="member-identity-actions member-identity-account-row">
        <button id="account-button" class="button button-outline" type="button" data-page-id="my-account" aria-label="Open my account">Account</button>
        <button id="logout-button" class="button button-outline" type="button">
          Log out <span aria-hidden="true">↗</span>
        </button>
      </div>
    </section>
  `;
}
