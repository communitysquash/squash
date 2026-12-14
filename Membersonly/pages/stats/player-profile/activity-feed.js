import { competitionPointsLabel } from "../../competition-points.js";
import {
  escapeHtml,
  formatPoints,
  mergeDuplicateTitleActivity,
  ordinal,
  renderCommunityTitleUnlockAnnouncement,
} from "./utils.js";

const competitionPages = {
  peteroberts: { label: "Wednesday Handicap", page: "wednesday-handicap" },
  juniorclubnight: { label: "Junior Handicap", page: "junior-handicap" },
  boxleagues: { label: "Box Leagues", page: "box-leagues" },
  generationcup: { label: "Generation Cup", page: "generation-cup" },
  racketballclubnight: { label: "Racketball Handicap", page: "racketball-handicap" },
  teams: { label: "Main teams", page: "teams" },
  ladies_teams: { label: "Ladies teams", page: "teams" },
  racketball_teams: { label: "Racketball teams", page: "teams" },
  sltc: {
    label: "Squash Levels Team Challenge",
    page: "squash-levels-team-challenge",
  },
};

function formatTeamMatch(match) {
  const date = new Date(`${match.played_on}T00:00:00`);
  const dateLabel = Number.isNaN(date.getTime())
    ? String(match.played_on || "Date unavailable")
    : date.toLocaleDateString([], { dateStyle: "medium" });
  const division = match.division_name || (
    match.division_number ? `Division ${match.division_number}` : "Division unavailable"
  );
  const gameScore =
    match.games_won !== null && match.games_won !== undefined &&
    match.games_lost !== null && match.games_lost !== undefined
      ? ` · ${formatPoints(match.games_won)}–${formatPoints(match.games_lost)}`
      : "";
  const result = match.result ? `${match.result}${gameScore}` : "Result pending";
  return `${dateLabel} · ${match.team_name || `Team ${match.team_number}`} vs ${match.opponent_team_name || "opponents"} · ${match.opponent_name || "Opponent unavailable"} · ${division} · String ${formatPoints(match.string_position)} · ${result}`;
}

function latestTeamMatch(matches) {
  return matches.reduce((latest, match) => {
    if (!latest) return match;
    return String(match?.played_on || "") >= String(latest?.played_on || "")
      ? match
      : latest;
  }, null);
}

// Links an opponent to their player profile. When they have no profile the
// link goes to the profile being viewed, as on the Stats overview.
function teamOpponentLink(match, fallbackKey) {
  const name = String(match?.opponent_name || "").trim();
  if (!name) return "";
  const playerKey = match?.opponent_key || fallbackKey;
  if (!playerKey) return escapeHtml(name);
  return `<a class="stats-player-link" href="#player-profile" data-player-profile-key="${escapeHtml(playerKey)}">${escapeHtml(name)}</a>`;
}

function renderCompetitionProgress(event, subject, playerKey) {
  const teamCompetitionLabels = {
    teams: "Main team results",
    ladies_teams: "Ladies team results",
    racketball_teams: "Racketball team results",
  };
  const teamPointsLabels = {
    teams: "Hampshire League Match",
    ladies_teams: "Ladies Hampshire League Match",
    racketball_teams: "Racketball Hampshire League Match",
  };
  const page = competitionPages[event.competition] || {
    label: event.competition || "Competition",
    page: "",
  };
  const competitionLink = page.page
    ? `<a href="#page-${escapeHtml(page.page)}" data-page-id="${escapeHtml(page.page)}" data-highlight-player-key="${escapeHtml(playerKey || "")}" data-highlight-season="${escapeHtml(event.season || "")}">`
    : "";
  const season = event.season
    ? ` <span class="profile-feed-season">· ${escapeHtml(event.season)} season</span>`
    : "";

  // A team match now reports through the points change, which carries the
  // match that earned the points. The points line itself is rendered by the
  // activity item below, so this block only labels the match.
  if (event.kind === "points" && teamPointsLabels[event.competition]) {
    const label = page.page
      ? `${competitionLink}${escapeHtml(teamPointsLabels[event.competition])}</a>`
      : escapeHtml(teamPointsLabels[event.competition]);
    const match = Array.isArray(event.team_matches) && event.team_matches.length
      ? latestTeamMatch(event.team_matches)
      : null;
    const opponent = match ? teamOpponentLink(match, playerKey) : "";
    return `
      <div class="profile-feed-competition">
        <strong class="profile-feed-event-label">${label}</strong>
        ${opponent ? `<p>${subject} played ${opponent}.</p>` : ""}
      </div>
    `;
  }

  if (
    event.kind !== "points" &&
    teamCompetitionLabels[event.competition] &&
    Array.isArray(event.team_matches)
  ) {
    return `
      <div class="profile-feed-competition">
        <strong class="profile-feed-event-label">${teamCompetitionLabels[event.competition]} · ${escapeHtml(event.season || "Season")}</strong>
        <ul class="profile-feed-team-matches">
          ${event.team_matches.map((match) => `<li>${escapeHtml(formatTeamMatch(match))}</li>`).join("")}
        </ul>
      </div>
    `;
  }
  const competitionLabel = page.page
    ? `${competitionLink}${escapeHtml(page.label)}</a>`
    : escapeHtml(page.label);
  const hasDetailedCompetitionPoints =
    event.competition_points_gained !== null &&
    event.competition_points_gained !== undefined;
  const pointsGained = Number(
    hasDetailedCompetitionPoints
      ? event.competition_points_gained
      : event.points_gained,
  );
  const hasPointsGained = Number.isFinite(pointsGained) && pointsGained > 0;
  const pointsLabel = competitionPointsLabel(event.competition);
  const previousRank = Number(event.previous_rank);
  const newRank = Number(event.new_rank);
  const movedUpThisSeason =
    Number.isInteger(previousRank) &&
    Number.isInteger(newRank) &&
    newRank > 0 &&
    newRank < previousRank &&
    hasPointsGained;
  const previousAllTimeRank = Number(event.all_time_previous_rank);
  const newAllTimeRank = Number(event.all_time_new_rank);
  const movedUpAllTime =
    Number.isInteger(previousAllTimeRank) &&
    Number.isInteger(newAllTimeRank) &&
    newAllTimeRank > 0 &&
    newAllTimeRank < previousAllTimeRank &&
    hasPointsGained;
  const allTimeStandingsLabel = page.page
    ? `<a href="#page-${escapeHtml(page.page)}" data-page-id="${escapeHtml(page.page)}" data-highlight-player-key="${escapeHtml(playerKey || "")}" data-highlight-all-time="true">all-time standings</a>`
    : "all-time standings";
  if (!hasPointsGained && !movedUpThisSeason && !movedUpAllTime) return "";

  return `
    <div class="profile-feed-competition">
      <strong class="profile-feed-event-label">${competitionLabel}${season}</strong>
      ${hasPointsGained
        ? `<p>${subject} earned <strong>+${formatPoints(pointsGained)} ${pointsLabel}</strong>.</p>`
        : ""}
      ${movedUpThisSeason
        ? `<p>${subject} climbed the ${escapeHtml(event.season || "current")} season standings from ${ordinal(previousRank)} to ${ordinal(newRank)}.</p>`
        : ""}
      ${movedUpAllTime
        ? `<p>${subject} climbed the ${allTimeStandingsLabel} from ${ordinal(previousAllTimeRank)} to ${ordinal(newAllTimeRank)}.</p>`
        : ""}
    </div>
  `;
}

/**
 * Renders the Player Feed section showing competition progress, points, rank climbs, and level-ups.
 */
export function renderProfileActivityPanel(
  activity,
  showAllHistory,
  isOwnProfile,
  playerName,
  playerKey,
) {
  const subject = isOwnProfile ? "You" : escapeHtml(playerName);
  const possessiveSubject = isOwnProfile ? "your" : `${escapeHtml(playerName)}’s`;
  const displayActivity = mergeDuplicateTitleActivity(activity, playerKey);
  const feedBody = !displayActivity.length
    ? `<p class="member-copy">${possessiveSubject} feed will show competition results and progress after new stats are imported.</p>`
    : `
      <ol class="profile-activity-list">
        ${displayActivity.map((item) => {
          const competitions = Array.isArray(item.changed_competitions)
            ? item.changed_competitions
            : [];
          const titleUnlocks = competitions.filter(
            (event) => event.competition === "titles" && event.title,
          );
          const pointsGained = Number(item.points_gained);
          const gainedCommunityPoints = Number.isFinite(pointsGained) && pointsGained > 0;
          const previousRank = Number(item.previous_rank);
          const newRank = Number(item.new_rank);
          const climbedCommunityRank =
            gainedCommunityPoints &&
            Number.isInteger(previousRank) &&
            Number.isInteger(newRank) &&
            newRank > 0 &&
            newRank < previousRank;
          const competitionProgress = competitions
            .filter((event) => event.competition !== "titles")
            .map((event) => renderCompetitionProgress(event, subject, playerKey))
            .filter(Boolean)
            .join("");
          const titleUnlockMessages = titleUnlocks.map((titleUnlock, index) =>
            renderCommunityTitleUnlockAnnouncement({
              title: titleUnlock.title,
              rank: titleUnlock.rank,
              communityPoints: titleUnlock.points_gained,
              playerName,
              isOwnProfile,
              showAccountPrompt: true,
              communityRankChange:
                climbedCommunityRank && index === 0
                  ? { previousRank, newRank }
                  : null,
              playerKey,
            }),
          ).join("");
          const leveledUp = item.previous_level !== null &&
            item.new_level !== null &&
            Number(item.new_level) > Number(item.previous_level);
          if (!competitionProgress && !titleUnlocks.length && !gainedCommunityPoints && !climbedCommunityRank && !leveledUp) {
            return "";
          }
          const date = new Date(item.created_at);
          const dateLabel = Number.isNaN(date.getTime())
            ? "Date unavailable"
            : date.toLocaleDateString([], { dateStyle: "long" });
          return `
            <li class="profile-activity-item${leveledUp ? " profile-activity-item-level-up" : ""}${titleUnlocks.length ? " profile-activity-item-title-unlock" : ""}">
              <div class="profile-activity-mark" aria-hidden="true">${leveledUp || titleUnlocks.length ? "★" : "↗"}</div>
              <div class="profile-activity-content">
                <time class="profile-feed-date" datetime="${escapeHtml(item.created_at)}">${escapeHtml(dateLabel)}</time>
                ${competitionProgress}
                ${titleUnlockMessages}
                ${gainedCommunityPoints && !titleUnlocks.length
                  ? `<p class="profile-feed-community-points">${subject} earned <strong>+${formatPoints(pointsGained)} <a href="#page-points" data-page-id="points" data-community-points-link>Community Points</a></strong>.</p>`
                  : ""}
                ${climbedCommunityRank && !titleUnlocks.length
                  ? `<p class="profile-feed-community-rank">${isOwnProfile ? "You are" : `${escapeHtml(playerName)} is`} now ranked <a href="#page-leaderboard" data-page-id="leaderboard" data-highlight-player-key="${escapeHtml(playerKey || "")}">${ordinal(newRank)}</a> in the Community Points leaderboard (up from ${ordinal(previousRank)}).</p>`
                  : ""}
                ${leveledUp
                  ? `<div class="profile-feed-level-up"><span>${isOwnProfile ? "Congratulations!" : `Level-up achievement for ${escapeHtml(playerName)}`}</span><strong>${isOwnProfile ? "You are" : `${escapeHtml(playerName)} is`} now Level ${formatPoints(item.new_level)}</strong></div>`
                  : ""}
              </div>
            </li>
          `;
        }).join("")}
      </ol>
      <button class="button button-outline profile-activity-history" type="button" data-show-all="${showAllHistory}">
        ${showAllHistory ? "Show recent updates" : "View full history"}
      </button>
    `;

  return `
    <section class="member-panel profile-activity-panel" aria-labelledby="profile-activity-title">
      <div class="member-kicker">RECENT ACHIEVEMENTS</div>
      <h2 id="profile-activity-title">Player Feed</h2>
      <p class="member-copy">Competition points, Community Points, rank improvements, level-ups and earned titles.</p>
      ${feedBody}
    </section>
  `;
}
