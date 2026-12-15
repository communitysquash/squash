// Shared helpers used across the public site, members area and Admin.
// Keep this module dependency-free so any page can import it.

export function escapeHtml(value) {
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

export function initials(name) {
  return String(name || "Member")
    .trim()
    .split(/\s+/)
    .slice(0, 2)
    .map((part) => part[0] || "")
    .join("")
    .toUpperCase();
}

export function playerProfileLink(name, playerKey) {
  const safeName = escapeHtml(name);
  if (!playerKey || name === "Anonymous player") return safeName;
  return `<a class="stats-player-link" href="#player-profile" data-player-profile-key="${escapeHtml(playerKey)}">${safeName}</a>`;
}
