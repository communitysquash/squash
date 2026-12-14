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

function hasIndependentActivityProgress(item) {
  const pointsGained = Number(item.points_gained);
  if (Number.isFinite(pointsGained) && pointsGained > 0) return true;

  const previousLevel = Number(item.previous_level);
  const newLevel = Number(item.new_level);
  return item.previous_level !== null &&
    item.previous_level !== undefined &&
    item.new_level !== null &&
    item.new_level !== undefined &&
    Number.isFinite(previousLevel) &&
    Number.isFinite(newLevel) &&
    newLevel > previousLevel;
}

function matchesTitleActivityEvent(progressEvent, titleEvent) {
  if (progressEvent.competition !== "titles") return false;
  if (progressEvent.title_id && titleEvent.title_id) {
    return progressEvent.title_id === titleEvent.title_id;
  }
  const progressPoints = Number(progressEvent.points_gained);
  const titlePoints = Number(titleEvent.points_gained);
  return progressEvent.points_gained !== null &&
    progressEvent.points_gained !== undefined &&
    titleEvent.points_gained !== null &&
    titleEvent.points_gained !== undefined &&
    Number.isFinite(progressPoints) &&
    progressPoints === titlePoints;
}

export function mergeDuplicateTitleActivity(activity, profilePlayerKey = null) {
  const rows = (Array.isArray(activity) ? activity : []).map((item) => ({
    ...item,
    changed_competitions: Array.isArray(item.changed_competitions)
      ? item.changed_competitions.map((event) => ({ ...event }))
      : [],
  }));
  const suppressedRows = new Set();

  rows.forEach((titleOnlyRow) => {
    if (hasIndependentActivityProgress(titleOnlyRow)) return;

    const titleEvents = titleOnlyRow.changed_competitions.filter(
      (event) => event.competition === "titles" && event.title,
    );
    if (!titleEvents.length) return;

    const ownerKey = profilePlayerKey || titleOnlyRow.player_key;
    if (!ownerKey) return;

    const progressRow = rows.find((candidate) =>
      candidate !== titleOnlyRow &&
      !suppressedRows.has(candidate) &&
      hasIndependentActivityProgress(candidate) &&
      (profilePlayerKey || candidate.player_key) === ownerKey &&
      candidate.created_at === titleOnlyRow.created_at &&
      titleEvents.some((titleEvent) =>
        candidate.changed_competitions.some((event) =>
          matchesTitleActivityEvent(event, titleEvent),
        ),
      ),
    );
    if (!progressRow) return;

    const matchedEvents = [];
    const usedProgressEvents = new Set();
    for (const titleEvent of titleEvents) {
      const progressEventIndex = progressRow.changed_competitions.findIndex(
        (event, index) => {
          return !usedProgressEvents.has(index) &&
            matchesTitleActivityEvent(event, titleEvent);
        },
      );
      if (progressEventIndex < 0) return;
      usedProgressEvents.add(progressEventIndex);
      matchedEvents.push({ progressEventIndex, titleEvent });
    }

    matchedEvents.forEach(({ progressEventIndex, titleEvent }) => {
      const progressEvent = progressRow.changed_competitions[progressEventIndex];
      progressRow.changed_competitions[progressEventIndex] = {
        ...progressEvent,
        ...titleEvent,
        previous_points: progressEvent.previous_points ?? titleEvent.previous_points,
        new_points: progressEvent.new_points ?? titleEvent.new_points,
        points_gained: progressEvent.points_gained ?? titleEvent.points_gained,
      };
    });
    suppressedRows.add(titleOnlyRow);
  });

  return rows.filter((item) => !suppressedRows.has(item));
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
  communityRankChange = null,
  playerKey = "",
}) {
  const player = isOwnProfile ? "You" : escapeHtml(playerName || "This player");
  const earnedSubject = isOwnProfile
    ? "You earned"
    : `${escapeHtml(playerName || "This player")} earned`;
  const titleRankClass = getCommunityTitleRankClass(rank);
  const points = Number(communityPoints ?? 0);
  const pointsLabel = points === 1 ? "Community Point" : "Community Points";
  const previousCommunityRank = Number(communityRankChange?.previousRank);
  const newCommunityRank = Number(communityRankChange?.newRank);
  const hasCommunityRankChange =
    Number.isInteger(previousCommunityRank) &&
    Number.isInteger(newCommunityRank) &&
    newCommunityRank > 0 &&
    newCommunityRank < previousCommunityRank;

  return `
    <div class="community-title-unlock-announcement">
      <span class="community-title-unlock-kicker">Congratulations!</span>
      <p class="community-title-unlock-headline">
        ${player} unlocked the title
        <span class="community-title-badge ${titleRankClass}">${escapeHtml(title)}</span>
      </p>
      <p class="community-title-unlock-points">${earnedSubject} <strong>+${formatPoints(points)} ${pointsLabel}</strong>.</p>
      ${hasCommunityRankChange
        ? `<p class="community-title-unlock-rank">${isOwnProfile ? "You are" : `${escapeHtml(playerName || "This player")} is`} now ranked <a href="#page-leaderboard" data-page-id="leaderboard" data-highlight-player-key="${escapeHtml(playerKey)}">${ordinal(newCommunityRank)}</a> in the Community Points leaderboard (up from ${ordinal(previousCommunityRank)}).</p>`
        : ""}
      ${showAccountPrompt
        ? '<p class="community-title-unlock-next">You can now select this title from <a class="stats-player-link" href="#page-my-account" data-page-id="my-account" data-scroll-target="account-titles-title">Settings in My Account</a>.</p>'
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
