import { competitionPointsLabel } from "../../competition-points.js";
import { escapeHtml, formatPoints, getRankTierClass, ordinal } from "./utils.js";

const COMPETITION_META = {
  boxleagues: { label: "Box Leagues", page: "box-leagues" },
  peteroberts: { label: "Wednesday Handicap", page: "wednesday-handicap" },
  juniorclubnight: { label: "Junior Handicap", page: "junior-handicap" },
  racketballclubnight: { label: "Racketball Handicap", page: "racketball-handicap" },
  generationcup: { label: "Generation Cup", page: "generation-cup" },
  sltc: { label: "Squash Levels Team Challenge", page: "squash-levels-team-challenge" },
  helper: { label: "Helping out", page: "" },
};

const TEAM_DIVISIONS = [
  { id: "teams", viewId: "main", label: "Main" },
  { id: "ladies_teams", viewId: "ladies", label: "Ladies" },
  { id: "racketball_teams", viewId: "racketball", label: "Racketball" },
];

const TEAM_COMPETITION_IDS = new Set(TEAM_DIVISIONS.map((d) => d.id));

const COMPETITION_ORDER = [
  "boxleagues",
  "peteroberts",
  "teams_hampshire",
  "generationcup",
  "racketballclubnight",
  "juniorclubnight",
  "sltc",
  "helper",
];

function seasonSortValue(season) {
  const match = String(season || "").match(/(\d{4})/);
  return match ? Number(match[1]) : 0;
}

function compareSeasonsDesc(a, b) {
  const diff = seasonSortValue(b) - seasonSortValue(a);
  if (diff !== 0) return diff;
  return String(b || "").localeCompare(String(a || ""));
}

function numericDetail(details, key) {
  if (!details || typeof details !== "object") return null;
  const raw = details[key];
  if (raw === null || raw === undefined || raw === "") return null;
  const num = Number(raw);
  return Number.isFinite(num) ? num : null;
}

function getCompetitionScore(row) {
  const score = numericDetail(row.details, "score");
  if (score !== null) return score;
  const points = numericDetail(row.details, "points");
  if (points !== null) return points;
  return 0;
}

function formatDate(value) {
  if (!value) return "Date unavailable";
  const date = new Date(String(value).includes("T") ? value : `${value}T00:00:00`);
  return Number.isNaN(date.getTime())
    ? String(value)
    : date.toLocaleDateString([], { dateStyle: "medium" });
}

function extractCompetitionTimeline(activity, competitionId) {
  const events = [];
  for (const item of activity || []) {
    const changed = Array.isArray(item.changed_competitions)
      ? item.changed_competitions
      : [];
    for (const entry of changed) {
      if (entry.competition !== competitionId) continue;
      const pointsGained = Number(entry.points_gained ?? 0);
      const compPointsGained = Number(entry.competition_points_gained ?? 0);
      const prevRank = Number(entry.previous_rank);
      const newRank = Number(entry.new_rank);
      const seasonRankImproved =
        Number.isInteger(prevRank) &&
        Number.isInteger(newRank) &&
        newRank > 0 &&
        newRank < prevRank;
      const prevAllTime = Number(entry.all_time_previous_rank);
      const newAllTime = Number(entry.all_time_new_rank);
      const allTimeRankImproved =
        Number.isInteger(prevAllTime) &&
        Number.isInteger(newAllTime) &&
        newAllTime > 0 &&
        newAllTime < prevAllTime;
      const hasTeamMatches = Array.isArray(entry.team_matches) && entry.team_matches.length > 0;

      if (
        pointsGained > 0 ||
        compPointsGained > 0 ||
        seasonRankImproved ||
        allTimeRankImproved ||
        hasTeamMatches
      ) {
        events.push({
          createdAt: item.created_at,
          season: entry.season || "",
          pointsGained: Number.isFinite(pointsGained) ? pointsGained : 0,
          compPointsGained: Number.isFinite(compPointsGained) ? compPointsGained : 0,
          prevRank: seasonRankImproved ? prevRank : null,
          newRank: seasonRankImproved ? newRank : null,
          prevAllTime: allTimeRankImproved ? prevAllTime : null,
          newAllTime: allTimeRankImproved ? newAllTime : null,
          teamMatchCount: hasTeamMatches ? entry.team_matches.length : 0,
        });
      }
    }
  }
  return events;
}

function renderTimelineSection(timeline, competitionId, heading = "Community Points & rank history") {
  const pointsLabel = competitionPointsLabel(competitionId);
  if (!timeline.length) {
    return `
      <div class="profile-comp-subsection">
        <h4>${escapeHtml(heading)}</h4>
        <p class="profile-comp-muted">No dated ranking changes recorded yet. Future stats updates will log dated rank and points changes here.</p>
      </div>
    `;
  }

  return `
    <div class="profile-comp-subsection">
      <h4>${escapeHtml(heading)}</h4>
      <ul class="profile-comp-timeline">
        ${timeline.map((event) => {
          const badges = [];
          if (event.pointsGained > 0) {
            badges.push(`<span class="profile-comp-badge profile-comp-badge-lime">+${formatPoints(event.pointsGained)} Community Points</span>`);
          }
          if (event.compPointsGained > 0) {
            badges.push(`<span class="profile-comp-badge">+${formatPoints(event.compPointsGained)} ${escapeHtml(pointsLabel)}</span>`);
          }
          if (event.prevRank && event.newRank) {
            badges.push(`<span class="profile-comp-badge profile-comp-badge-rank">${escapeHtml(event.season || "Season")}: ${ordinal(event.prevRank)} → ${ordinal(event.newRank)}</span>`);
          }
          if (event.prevAllTime && event.newAllTime) {
            badges.push(`<span class="profile-comp-badge profile-comp-badge-rank">All-time: ${ordinal(event.prevAllTime)} → ${ordinal(event.newAllTime)}</span>`);
          }
          if (event.teamMatchCount > 0 && !badges.length) {
            badges.push(`<span class="profile-comp-badge">${formatPoints(event.teamMatchCount)} team match${event.teamMatchCount === 1 ? "" : "es"} recorded</span>`);
          }
          return `
            <li class="profile-comp-timeline-item">
              <time datetime="${escapeHtml(event.createdAt)}">${escapeHtml(formatDate(event.createdAt))}</time>
              <div class="profile-comp-timeline-badges">${badges.join("")}</div>
            </li>
          `;
        }).join("")}
      </ul>
    </div>
  `;
}

function renderSeasonHighlights(details) {
  if (!details || typeof details !== "object") return "";
  const parts = [];
  const highBox = numericDetail(details, "highBox");
  const champions = numericDetail(details, "leagueChampions");
  const weeklyWins = numericDetail(details, "weeklyWins");
  const runnersUp = numericDetail(details, "runnersUp");
  const weeks = numericDetail(details, "weeks");
  const won = numericDetail(details, "won") ?? numericDetail(details, "wins");
  const played = numericDetail(details, "matchesPlayed") ?? numericDetail(details, "played") ?? numericDetail(details, "games");

  if (played !== null && won !== null) parts.push(`${formatPoints(won)}/${formatPoints(played)} won`);
  else if (won !== null) parts.push(`${formatPoints(won)} won`);
  if (weeks !== null) parts.push(`${formatPoints(weeks)} wks`);
  if (highBox !== null) parts.push(`Top box ${formatPoints(highBox)}`);
  if (champions !== null && champions > 0) parts.push(`${formatPoints(champions)}× champ`);
  if (weeklyWins !== null && weeklyWins > 0) parts.push(`${formatPoints(weeklyWins)}× 1st`);
  if (runnersUp !== null && runnersUp > 0) parts.push(`${formatPoints(runnersUp)}× 2nd`);
  return parts.join(" · ");
}

function renderIndividualCompetitionCard(competitionId, rows, timeline, playerKey) {
  const meta = COMPETITION_META[competitionId] || {
    label: rows[0]?.competition || competitionId,
    page: "",
  };
  const pointsLabel = competitionPointsLabel(competitionId);
  const sortedSeasons = [...rows].sort((a, b) => compareSeasonsDesc(a.season, b.season));
  const latestSeason = sortedSeasons[0];
  const allTimeRank = latestSeason?.all_time_rank;
  const latestRank = latestSeason?.season_rank;
  const totalCompScore = sortedSeasons.reduce((sum, row) => sum + getCompetitionScore(row), 0);
  const totalCommunityPoints = sortedSeasons.reduce((sum, row) => sum + Number(row.points ?? 0), 0);

  const viewLink = meta.page
    ? `<a class="profile-comp-link" href="#page-${escapeHtml(meta.page)}" data-page-id="${escapeHtml(meta.page)}" data-highlight-player-key="${escapeHtml(playerKey)}">View table ›</a>`
    : "";

  return `
    <article class="profile-comp-card">
      <header class="profile-comp-header">
        <div>
          <h3>${escapeHtml(meta.label)}</h3>
          <p class="profile-comp-subtitle">${sortedSeasons.length} season${sortedSeasons.length === 1 ? "" : "s"} played</p>
        </div>
        ${viewLink}
      </header>
      <div class="profile-comp-metrics">
        <div class="profile-comp-metric ${getRankTierClass(allTimeRank)}">
          <span>ALL-TIME RANK</span>
          <strong>${allTimeRank ? `#${escapeHtml(allTimeRank)}` : "—"}</strong>
        </div>
        <div class="profile-comp-metric ${getRankTierClass(latestRank)}">
          <span>${escapeHtml((latestSeason?.season || "LATEST").toUpperCase())}</span>
          <strong>${latestRank ? `#${escapeHtml(latestRank)}` : "—"}</strong>
        </div>
        <div class="profile-comp-metric">
          <span>${escapeHtml(pointsLabel.toUpperCase())}</span>
          <strong>${formatPoints(totalCompScore)}</strong>
        </div>
        <div class="profile-comp-metric profile-comp-metric-accent">
          <span>COMMUNITY PTS</span>
          <strong>${formatPoints(totalCommunityPoints)}</strong>
        </div>
      </div>
      <details class="profile-comp-details">
        <summary>
          <span>Season breakdown &amp; rank history</span>
          <span class="profile-comp-summary-chevron" aria-hidden="true">▾</span>
        </summary>
        <div class="profile-comp-details-body">
          <div class="profile-comp-subsection">
            <h4>Seasons &amp; standings</h4>
            <ul class="profile-comp-season-list">
              ${sortedSeasons.map((row) => {
                const score = getCompetitionScore(row);
                const highlights = renderSeasonHighlights(row.details);
                const rankTier = getRankTierClass(row.season_rank);
                return `
                  <li class="profile-comp-season-row">
                    <div class="profile-comp-season-main">
                      <strong>${escapeHtml(row.season)}</strong>
                      <span class="profile-comp-season-rank ${rankTier}">${row.season_rank ? `Rank #${escapeHtml(row.season_rank)}` : "Unranked"}</span>
                    </div>
                    <div class="profile-comp-season-stats">
                      <span>${formatPoints(score)} ${escapeHtml(pointsLabel)}</span>
                      <span class="profile-comp-season-cp">+${formatPoints(row.points)} Community Pts</span>
                    </div>
                    ${highlights ? `<p class="profile-comp-season-extra">${escapeHtml(highlights)}</p>` : ""}
                  </li>
                `;
              }).join("")}
            </ul>
          </div>
          ${renderTimelineSection(timeline, competitionId)}
        </div>
      </details>
    </article>
  `;
}

function renderTeamMatchRow(match) {
  const won = String(match.result || "").toLowerCase() === "won";
  const hasScore =
    match.games_won !== null &&
    match.games_won !== undefined &&
    match.games_lost !== null &&
    match.games_lost !== undefined;
  const scoreText = hasScore
    ? `${formatPoints(match.games_won)}–${formatPoints(match.games_lost)}`
    : "";
  const teamLabel = match.team_name || (match.team_number ? `Team ${match.team_number}` : "Team");
  const oppTeamLabel = match.opponent_team_name || "Opponents";
  const division = match.division_name || (
    match.division_number ? `Div ${match.division_number}` : ""
  );
  const metaParts = [
    `${teamLabel} vs ${oppTeamLabel}`,
    division,
    match.string_position ? `String ${formatPoints(match.string_position)}` : "",
  ].filter(Boolean);

  return `
    <li class="profile-team-match-row">
      <div class="profile-team-match-top">
        <time datetime="${escapeHtml(match.played_on)}">${escapeHtml(formatDate(match.played_on))}</time>
        <span class="profile-team-result ${won ? "profile-team-result-won" : "profile-team-result-lost"}">
          ${escapeHtml(match.result || "Played")}${scoreText ? ` · ${scoreText}` : ""}
        </span>
      </div>
      <div class="profile-team-match-opponent">vs ${escapeHtml(match.opponent_name || "Opponent unavailable")}</div>
      <div class="profile-team-match-meta">${escapeHtml(metaParts.join(" · "))}</div>
    </li>
  `;
}

function renderTeamDivisionBreakdown(division, seasons, matches, compStatRows, timeline) {
  const sortedSeasons = [...seasons].sort((a, b) => compareSeasonsDesc(a.season, b.season));
  const played = sortedSeasons.reduce((sum, s) => sum + Number(s.matches_played ?? 0), 0);
  const won = sortedSeasons.reduce((sum, s) => sum + Number(s.matches_won ?? 0), 0);
  const winRate = played > 0 ? Math.round((won / played) * 100) : 0;
  const totalCp = (compStatRows || []).reduce((sum, r) => sum + Number(r.points ?? 0), 0);
  const cpBySeason = new Map(
    (compStatRows || []).map((row) => [row.season, Number(row.points ?? 0)]),
  );

  return `
    <section class="profile-team-split">
      <header class="profile-team-split-header">
        <h4>${escapeHtml(division.label)}</h4>
        <span>${formatPoints(won)}/${formatPoints(played)} won (${winRate}%) · +${formatPoints(totalCp)} Community Pts</span>
      </header>
      <div class="profile-comp-subsection">
        <h4>Match results (${formatPoints(matches.length)})</h4>
        ${matches.length
          ? `<ul class="profile-team-match-list">${matches.map(renderTeamMatchRow).join("")}</ul>`
          : `<p class="profile-comp-muted">Individual match records are not available yet.</p>`}
      </div>
      ${sortedSeasons.length ? `
        <div class="profile-comp-subsection">
          <h4>Season summary</h4>
          <ul class="profile-comp-season-list">
            ${sortedSeasons.map((row) => {
              const seasonCp = cpBySeason.get(row.season) ?? 0;
              return `
                <li class="profile-comp-season-row">
                  <div class="profile-comp-season-main">
                    <strong>${escapeHtml(row.season)}</strong>
                    <span class="profile-comp-season-rank">${row.highest_team ? `Team ${formatPoints(row.highest_team)}` : ""}</span>
                  </div>
                  <div class="profile-comp-season-stats">
                    <span>${formatPoints(row.matches_won)}/${formatPoints(row.matches_played)} won · ${formatPoints(row.games_won)} games</span>
                    <span class="profile-comp-season-cp">+${formatPoints(seasonCp)} Community Pts</span>
                  </div>
                </li>
              `;
            }).join("")}
          </ul>
        </div>
      ` : ""}
      ${renderTimelineSection(timeline, division.id, `${division.label} Community Points & updates`)}
    </section>
  `;
}

function renderHampshireTeamsCard(
  teamSeasonsById,
  teamMatchesById,
  compById,
  fullActivity,
  playerKey,
) {
  const playedDivisions = TEAM_DIVISIONS.filter((division) => {
    const hasSeasons = (teamSeasonsById.get(division.id) || []).length > 0;
    const hasMatches = (teamMatchesById.get(division.id) || []).length > 0;
    const hasComp = (compById.get(division.id) || []).length > 0;
    return hasSeasons || hasMatches || hasComp;
  });

  if (!playedDivisions.length) return "";

  const allSeasons = playedDivisions.flatMap((d) => teamSeasonsById.get(d.id) || []);
  const allMatches = playedDivisions.flatMap((d) => teamMatchesById.get(d.id) || []);
  const allCompRows = playedDivisions.flatMap((d) => compById.get(d.id) || []);

  const totalPlayed = allSeasons.reduce((sum, s) => sum + Number(s.matches_played ?? 0), 0);
  const totalWon = allSeasons.reduce((sum, s) => sum + Number(s.matches_won ?? 0), 0);
  const totalGamesWon = allSeasons.reduce((sum, s) => sum + Number(s.games_won ?? 0), 0);
  const winRate = totalPlayed > 0 ? Math.round((totalWon / totalPlayed) * 100) : 0;
  const highestTeams = allSeasons
    .map((s) => Number(s.highest_team))
    .filter((n) => Number.isInteger(n) && n > 0);
  const bestTeam = highestTeams.length ? Math.min(...highestTeams) : null;
  const totalCommunityPoints = allCompRows.reduce((sum, row) => sum + Number(row.points ?? 0), 0);
  const divisionSummary = playedDivisions.map((d) => d.label).join(" · ");

  return `
    <article class="profile-comp-card">
      <header class="profile-comp-header">
        <div>
          <h3>Teams - Hampshire League</h3>
          <p class="profile-comp-subtitle">${escapeHtml(divisionSummary)} · ${formatPoints(totalPlayed)} match${totalPlayed === 1 ? "" : "es"}</p>
        </div>
        <a class="profile-comp-link" href="#page-teams" data-page-id="teams" data-highlight-player-key="${escapeHtml(playerKey)}">View table ›</a>
      </header>
      <div class="profile-comp-metrics">
        <div class="profile-comp-metric">
          <span>MATCHES WON</span>
          <strong>${formatPoints(totalWon)} / ${formatPoints(totalPlayed)} (${winRate}%)</strong>
        </div>
        <div class="profile-comp-metric">
          <span>GAMES WON</span>
          <strong>${formatPoints(totalGamesWon)}</strong>
        </div>
        <div class="profile-comp-metric">
          <span>HIGHEST TEAM</span>
          <strong>${bestTeam ? `Team ${formatPoints(bestTeam)}` : "—"}</strong>
        </div>
        <div class="profile-comp-metric profile-comp-metric-accent">
          <span>COMMUNITY PTS</span>
          <strong>${formatPoints(totalCommunityPoints)}</strong>
        </div>
      </div>
      <details class="profile-comp-details">
        <summary>
          <span>Results &amp; breakdown (${formatPoints(allMatches.length)} match${allMatches.length === 1 ? "" : "es"})</span>
          <span class="profile-comp-summary-chevron" aria-hidden="true">▾</span>
        </summary>
        <div class="profile-comp-details-body">
          ${playedDivisions
            .map((division) =>
              renderTeamDivisionBreakdown(
                division,
                teamSeasonsById.get(division.id) || [],
                teamMatchesById.get(division.id) || [],
                compById.get(division.id) || [],
                extractCompetitionTimeline(fullActivity, division.id),
              ),
            )
            .join("")}
        </div>
      </details>
    </article>
  `;
}

/**
 * Loads all competition standings, team match results, and renders a panel
 * for each competition the player has participated in.
 */
export async function renderPlayerCompetitionsSection(supabase, playerKey, fullActivity) {
  const [compResult, teamStatsResult, teamMatchesResult] = await Promise.all([
    supabase
      .from("member_competition_stats")
      .select("competition, competition_id, season, points, details, season_rank, all_time_rank")
      .eq("player_key", playerKey),
    supabase
      .from("member_team_stats")
      .select("competition_id, season, matches_played, matches_won, games_won, highest_team")
      .eq("player_key", playerKey),
    supabase
      .from("member_team_player_match_stats")
      .select("competition_id, season, played_on, opponent_name, team_number, team_name, opponent_team_name, division_name, division_number, string_position, result, games_won, games_lost")
      .eq("player_key", playerKey)
      .order("played_on", { ascending: false }),
  ]);

  if (compResult.error && teamStatsResult.error) {
    console.error("Player competitions load failed:", compResult.error.message);
    return `
      <section class="member-panel profile-competitions-panel" aria-labelledby="profile-competitions-title">
        <div class="member-kicker">COMPETITIONS</div>
        <h2 id="profile-competitions-title">Competitions &amp; Standings</h2>
        <p class="member-error">Competition standings could not be loaded right now.</p>
      </section>
    `;
  }

  const compRows = compResult.data || [];
  const teamStatRows = teamStatsResult.data || [];
  const teamMatchRows = teamMatchesResult.data || [];

  const compById = new Map();
  for (const row of compRows) {
    const id = row.competition_id;
    if (id === "titles") continue;
    if (!compById.has(id)) compById.set(id, []);
    compById.get(id).push(row);
  }

  const viewToId = new Map(TEAM_DIVISIONS.map((d) => [d.viewId, d.id]));

  const teamSeasonsById = new Map();
  for (const row of teamStatRows) {
    const mappedId = viewToId.get(row.competition_id) || "teams";
    if (!teamSeasonsById.has(mappedId)) teamSeasonsById.set(mappedId, []);
    teamSeasonsById.get(mappedId).push(row);
  }

  const teamMatchesById = new Map();
  for (const row of teamMatchRows) {
    const mappedId = viewToId.get(row.competition_id) || "teams";
    if (!teamMatchesById.has(mappedId)) teamMatchesById.set(mappedId, []);
    teamMatchesById.get(mappedId).push(row);
  }

  const individualIds = [...compById.keys()].filter(
    (id) =>
      !TEAM_COMPETITION_IDS.has(id) &&
      // The zero-points helper row every non-player account starts with
      // is bookkeeping, not a competition to show off.
      !(
        id === "helper" &&
        (compById.get(id) || []).reduce(
          (total, row) => total + Number(row.points || 0),
          0,
        ) <= 0
      ),
  );
  const hasTeams = TEAM_DIVISIONS.some(
    (d) =>
      teamSeasonsById.has(d.id) ||
      teamMatchesById.has(d.id) ||
      compById.has(d.id),
  );

  const orderedEntries = [...individualIds, ...(hasTeams ? ["teams_hampshire"] : [])]
    .sort((a, b) => {
      const indexA = COMPETITION_ORDER.indexOf(a);
      const indexB = COMPETITION_ORDER.indexOf(b);
      return (indexA === -1 ? 999 : indexA) - (indexB === -1 ? 999 : indexB);
    });

  const cardsHtml = orderedEntries
    .map((id) => {
      if (id === "teams_hampshire") {
        return renderHampshireTeamsCard(
          teamSeasonsById,
          teamMatchesById,
          compById,
          fullActivity,
          playerKey,
        );
      }
      return renderIndividualCompetitionCard(
        id,
        compById.get(id) || [],
        extractCompetitionTimeline(fullActivity, id),
        playerKey,
      );
    })
    .filter(Boolean)
    .join("");

  return `
    <section class="member-panel profile-competitions-panel" aria-labelledby="profile-competitions-title">
      <div class="member-kicker">COMPETITIONS</div>
      <h2 id="profile-competitions-title">Competitions &amp; Standings</h2>
      <p class="member-copy">Standings, competition points, and Community Points earned across every competition played.</p>
      ${cardsHtml
        ? `<div class="profile-comp-grid">${cardsHtml}</div>`
        : `<p class="member-copy">No competition results recorded yet.</p>`}
    </section>
  `;
}
