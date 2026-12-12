/**
 * Shared formatting and escaping utilities for player profile modules.
 */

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

export function getInitials(name, fallback = "?") {
  const result = String(name || "")
    .trim()
    .split(/\s+/)
    .slice(0, 2)
    .map((part) => part[0] || "")
    .join("")
    .toUpperCase();
  return result || fallback;
}

export function formatPoints(value) {
  const points = Number(value ?? 0);
  return Number.isFinite(points) ? points.toLocaleString() : "0";
}

export function getCommunityTitleRankClass(rankValue) {
  const rank = Number(rankValue);
  return Number.isInteger(rank) && rank >= 2 && rank <= 8
    ? `player-profile-title-rank-${rank}`
    : "";
}

export function renderCommunityTitleUnlockAnnouncement({
  title,
  rank,
  communityPoints,
  playerName,
  isOwnProfile = false,
  showAccountPrompt = false,
}) {
  const player = isOwnProfile ? "You" : escapeHtml(playerName || "This player");
  const earnedSubject = isOwnProfile
    ? "You earned"
    : `${escapeHtml(playerName || "This player")} earned`;
  const titleRankClass = getCommunityTitleRankClass(rank);
  const points = Number(communityPoints ?? 0);
  const pointsLabel = points === 1 ? "Community Point" : "Community Points";

  return `
    <div class="community-title-unlock-announcement">
      <span class="community-title-unlock-kicker">Congratulations!</span>
      <p class="community-title-unlock-headline">
        ${player} unlocked
        <span class="community-title-badge ${titleRankClass}">${escapeHtml(title)}</span>
      </p>
      <p class="community-title-unlock-points">${earnedSubject} <strong>+${formatPoints(points)} ${pointsLabel}</strong>.</p>
      ${showAccountPrompt
        ? '<p class="community-title-unlock-next">You can now select this title from Settings in My Account.</p>'
        : ""}
    </div>
  `;
}

export function ordinal(value) {
  const place = Number(value);
  if (!Number.isInteger(place) || place < 1) return "";
  const suffix =
    place % 100 >= 11 && place % 100 <= 13
      ? "th"
      : ({ 1: "st", 2: "nd", 3: "rd" }[place % 10] || "th");
  return `${place}${suffix}`;
}

export function getRankTierClass(rankValue) {
  const rank = Number(rankValue);
  if (!Number.isInteger(rank) || rank < 1) return "";
  if (rank === 1) return "profile-rank-tier-1";
  if (rank <= 5) return "profile-rank-tier-top5";
  if (rank <= 10) return "profile-rank-tier-top10";
  return "";
}
