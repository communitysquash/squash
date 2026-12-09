import { importCompetitionData } from "./import.js";
import { renderPlayerProfile } from "./player-profile.js";
import { renderCommunityPointsPage } from "./points-formula.js";
import {
  competitionName,
  competitionPointsLabel,
} from "../competition-points.js";

let activePlayerProfileKey = null;
let showAllProfileShouts = false;
let showAllProfileActivity = false;
let overviewActivityRows = null;
let overviewActivityHasMore = false;
let overviewActivityLoading = false;
let overviewActivityError = "";
const overviewActivityPageSize = 100;
const overviewActivityFetchSize = overviewActivityPageSize + 1;

const pageCompetitionIds = {
  "box-leagues": "boxleagues",
  "generation-cup": "generationcup",
  "junior-handicap": "juniorclubnight",
  "racketball-handicap": "racketballclubnight",
  "squash-levels-team-challenge": "sltc",
  "wednesday-handicap": "peteroberts",
  teams: "teams",
};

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

function formatNumber(value) {
  const number = Number(value);
  return Number.isFinite(number) ? number.toLocaleString() : "—";
}

function formatOrdinal(value) {
  const number = Number(value);
  if (!Number.isInteger(number) || number < 1) return "—";
  const suffix =
    number % 100 >= 11 && number % 100 <= 13
      ? "th"
      : ({ 1: "st", 2: "nd", 3: "rd" }[number % 10] || "th");
  return `${formatNumber(number)}${suffix}`;
}

function formatPoints(value) {
  return formatNumber(value);
}

function formatTeamMatchActivity(match) {
  const date = new Date(`${match.played_on}T00:00:00`);
  const dateLabel = Number.isNaN(date.getTime())
    ? String(match.played_on || "Date unavailable")
    : date.toLocaleDateString([], { dateStyle: "medium" });
  const gameScore =
    match.games_won !== null && match.games_won !== undefined &&
    match.games_lost !== null && match.games_lost !== undefined
      ? ` · ${formatNumber(match.games_won)}–${formatNumber(match.games_lost)}`
      : "";
  const result = match.result ? `${match.result}${gameScore}` : "Result pending";
  const division = match.division_name || (
    match.division_number ? `Division ${match.division_number}` : "Division unavailable"
  );
  return `${dateLabel} · ${match.team_name || `Team ${match.team_number}`} vs ${match.opponent_team_name || "opponents"} · ${match.opponent_name || "Opponent unavailable"} · ${division} · String ${formatNumber(match.string_position)} · ${result}`;
}

function playerProfileLink(name, playerKey) {
  const safeName = escapeHtml(name);
  if (!playerKey || name === "Anonymous player") return safeName;
  return `<a class="stats-player-link" href="#player-profile" data-player-profile-key="${escapeHtml(playerKey)}">${safeName}</a>`;
}

async function loadView(supabase, view, select = "*") {
  const allRows = [];
  const pageSize = 1000;
  for (let offset = 0; ; offset += pageSize) {
    const { data, error } = await supabase
      .from(view)
      .select(select)
      .range(offset, offset + pageSize - 1);
    if (error) {
      console.error(`${view} load failed:`, error.message);
      throw new Error("Competition information could not be loaded.");
    }
    allRows.push(...(data || []));
    if (!data || data.length < pageSize) break;
  }
  return allRows;
}

function renderError(message) {
  return `
    <section class="member-panel">
      <p class="member-error">${escapeHtml(message)}</p>
    </section>
  `;
}

function renderTable(rows, headings, rowValues, renderCells) {
  if (!rows.length) {
    return '<p class="member-copy">There are no results for this page yet.</p>';
  }

  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead><tr>${headings.map((heading) => `<th scope="col">${escapeHtml(heading)}</th>`).join("")}</tr></thead>
        <tbody>
          ${rows
            .map(
              (row) => `
                <tr>${renderCells
                  ? renderCells(row)
                  : rowValues(row).map((value) => `<td>${escapeHtml(value)}</td>`).join("")}</tr>
              `,
            )
            .join("")}
        </tbody>
      </table>
    </div>
  `;
}

function renderStatDetails(details, competitionId) {
  if (!details || typeof details !== "object") return "";
  const entries = Object.entries(details).filter(
    ([key, value]) => key !== "place" && value !== "",
  );
  if (!entries.length) return "";
  const labels = {
    eventsPlayed: "Events played",
    highBox: "Highest box",
    leagueChampions: "League championships",
    matchesPlayed: "Matches played",
    runnersUp: "Runners-up",
    weeklyWins: "Weekly wins",
    weeks: "Weeks played",
    won: "Matches won",
  };
  labels.score = competitionPointsLabel(competitionId);
  labels.points = competitionPointsLabel(competitionId);
  return `
    <details class="stat-details">
      <summary>View result details</summary>
      <dl>
        ${entries
          .map(
            ([label, value]) => `
              <div><dt>${escapeHtml(labels[label] || label)}</dt><dd>${escapeHtml(value)}</dd></div>
            `,
          )
          .join("")}
      </dl>
    </details>
  `;
}

function renderHandicapTable(
  rows,
  columns,
  defaultSort = "score",
  defaultDirection = "desc",
  aggregateAllSeasons = false,
) {
  const getValues = (row) => ({
    season: row.season,
    place: row.season_rank,
    player: row.player_name,
    score: row.details?.score,
    points: row.details?.points,
    games: row.details?.games,
    wins: row.details?.wins,
    won: row.details?.won,
    weeklyWins: row.details?.weeklyWins,
    runnersUp: row.details?.runnersUp,
    weeks: row.details?.weeks,
    seasons: row.details?.seasons,
    played: row.details?.played,
    highBox: row.details?.highBox,
    leagueChampions: row.details?.leagueChampions,
  });
  const sortType = columns.find(([key]) => key === defaultSort)?.[2];
  const sortedRows = [...rows].sort((left, right) => {
    const leftValues = getValues(left);
    const rightValues = getValues(right);
    let comparison =
      sortType === "number"
        ? Number(leftValues[defaultSort] || 0) -
          Number(rightValues[defaultSort] || 0)
        : String(leftValues[defaultSort] || "").localeCompare(
            String(rightValues[defaultSort] || ""),
            undefined,
            { numeric: true, sensitivity: "base" },
          );
    if (defaultDirection === "desc") comparison *= -1;
    return (
      right.season.localeCompare(left.season) ||
      comparison ||
      Number(leftValues.place || 9999) - Number(rightValues.place || 9999) ||
      left.player_name.localeCompare(right.player_name)
    );
  });

  return `
    <div class="table-wrap">
      <table id="competition-results-table" class="member-table" data-default-sort="${defaultSort}" data-default-direction="${defaultDirection}" data-aggregate-all-seasons="${aggregateAllSeasons}">
        <thead><tr>
          ${columns
            .map(
              ([key, label, type]) => `
                <th scope="col" data-sort-column="${key}" data-sort-type="${type}" aria-sort="${key === defaultSort ? (defaultDirection === "desc" ? "descending" : "ascending") : "none"}">
                  <button class="stats-sort-button" type="button" data-sort-key="${key}" data-sort-type="${type}" data-default-direction="${key === "score" || key === "points" ? "desc" : "asc"}" aria-label="Sort by ${label}">
                    ${label}<span aria-hidden="true">${key === defaultSort ? (defaultDirection === "desc" ? " ↓" : " ↑") : ""}</span>
                  </button>
                </th>
              `,
            )
            .join("")}
        </tr></thead>
        <tbody>
          ${sortedRows
            .map((row) => {
              const values = getValues(row);

              return `
                <tr
                  data-player-key="${escapeHtml(row.player_key || "")}"
                  data-all-time-rank="${escapeHtml(row.all_time_rank ?? "")}"
                  ${columns
                    .map(
                      ([key, , type]) =>
                        `data-${key.replace(/[A-Z]/g, (letter) => `-${letter.toLowerCase()}`)}="${escapeHtml(type === "number" ? Number(values[key]) || 0 : key === "player" ? String(values[key] || "").toLowerCase() : values[key])}"`,
                    )
                    .join(" ")}
                >
                  ${columns
                    .map(([key]) =>
                      key === "player"
                        ? `<td>${playerProfileLink(values[key], row.player_key)}</td>`
                        : `<td>${escapeHtml(values[key] === "" || values[key] === null || values[key] === undefined ? "—" : values[key])}</td>`,
                    )
                    .join("")}
                </tr>
              `;
            })
            .join("")}
        </tbody>
      </table>
    </div>
  `;
}

function renderCompetitionRows(rows, isWednesdayHandicap = false) {
  const seasons = [...new Set(rows.map((row) => row.season))]
    .filter(Boolean)
    .sort((left, right) => right.localeCompare(left));
  const recentSeasonDefault =
    isWednesdayHandicap || rows[0]?.competition_id === "juniorclubnight";
  const sortedRows = [...rows].sort(
    (left, right) =>
      right.season.localeCompare(left.season) ||
      Number(left.season_rank || 9999) -
        Number(right.season_rank || 9999) ||
      String(left.player_name).localeCompare(String(right.player_name)),
  );

  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">MEMBER STATS</p>
          <h1>${escapeHtml(rows[0]?.competition || "Competition")}</h1>
          <p class="member-copy">
            ${rows[0]?.competition_id === "boxleagues"
              ? "All-time Box League records, with every statistic shown. Search for a player or select a column heading to sort."
              : "Browse current and historic results. Choose a season to narrow the table, or search for a player."}
          </p>
        </div>
        <span class="stats-count">${rows.length.toLocaleString()} results</span>
      </div>
      <div class="member-panel competition-panel">
        <div class="stats-controls">
          ${rows[0]?.competition_id === "boxleagues" ? "" : `
            <label>
              <span>Season</span>
              <select id="stats-season-filter">
                <option value="" ${recentSeasonDefault ? "" : "selected"}>All seasons</option>
                ${seasons.map((season, index) => `<option value="${escapeHtml(season)}" ${recentSeasonDefault && index === 0 ? "selected" : ""}>${escapeHtml(season)}</option>`).join("")}
              </select>
            </label>
          `}
          <label class="stats-search">
            <span>Find a player</span>
            <input id="stats-player-filter" type="search" placeholder="Type a name" autocomplete="off" />
          </label>
        </div>
        ${
          sortedRows.length
            ? isWednesdayHandicap
              ? renderHandicapTable(rows, [
                  ["season", "Season", "text"],
                  ["place", "Season rank", "number"],
                  ["player", "Player", "text"],
                  ["score", "Handicap points", "number"],
                  ["games", "Games played", "number"],
                  ["wins", "Games won", "number"],
                  ["weeklyWins", "1st places", "number"],
                  ["runnersUp", "2nd places", "number"],
                  ["weeks", "Weeks played", "number"],
                ], "score", "desc", true)
              : rows[0]?.competition_id === "boxleagues"
                ? renderHandicapTable(
                    rows,
                    [
                      ["place", "All-time rank", "number"],
                      ["player", "Player", "text"],
                      ["seasons", "Months played (seasons)", "number"],
                      ["played", "Matches played", "number"],
                      ["won", "Matches won", "number"],
                      ["points", "Box League points", "number"],
                      ["highBox", "Highest box", "number"],
                      ["leagueChampions", "League championships", "number"],
                    ],
                    "points",
                    "desc",
                  )
              : rows[0]?.competition_id === "juniorclubnight"
                ? renderHandicapTable(
                    rows,
                    [
                      ["season", "Season", "text"],
                      ["place", "Season rank", "number"],
                      ["player", "Player", "text"],
                      ["score", "Junior Handicap points", "number"],
                      ["weeks", "Weeks played", "number"],
                    ],
                    "place",
                    "asc",
                    true,
                  )
              : `<div class="table-wrap">
                <table id="competition-results-table" class="member-table">
                  <thead><tr>
                    <th scope="col">Season</th>
                    <th scope="col">Season rank</th>
                    <th scope="col">All-time rank</th>
                    <th scope="col">Player</th>
                    <th scope="col">${escapeHtml(competitionPointsLabel(rows[0]?.competition_id))}</th>
                    <th scope="col">Community Points</th>
                    <th scope="col">Result details</th>
                  </tr></thead>
                  <tbody>
                    ${sortedRows
                      .map(
                        (row) => `
                          <tr data-season="${escapeHtml(row.season)}" data-player="${escapeHtml(row.player_name.toLowerCase())}" data-player-key="${escapeHtml(row.player_key || "")}">
                            <td>${escapeHtml(row.season)}</td>
                            <td>${escapeHtml(row.season_rank ?? "—")}</td>
                            <td>${escapeHtml(row.all_time_rank ?? "—")}</td>
                            <td>${playerProfileLink(row.player_name, row.player_key)}</td>
                            <td>${formatPoints(row.details?.score ?? row.details?.points)}</td>
                            <td>${formatPoints(row.points)}</td>
                            <td>${renderStatDetails(row.details, row.competition_id)}</td>
                          </tr>
                        `,
                      )
                      .join("")}
                  </tbody>
                </table>
              </div>`
            : '<p class="member-copy">There are no results for this competition yet.</p>'
        }
        <p id="stats-filter-empty" class="member-copy" hidden>No results match these filters.</p>
      </div>
      <p class="member-note">
        If a member has chosen to hide their name, their results are shown as
        “Anonymous player.” In the combined all-seasons view, those rows stay
        separate because their names are hidden.
      </p>
    </section>
  `;
}

async function renderTeamsPage(supabase) {
  const rows = await loadView(supabase, "member_team_stats");
  const seasons = [...new Set(rows.map((row) => row.season))]
    .filter(Boolean)
    .sort((left, right) => right.localeCompare(left));
  const currentSeason = seasons[0] || "";
  const winRateFor = (row) => {
    const matchesPlayed = Number(row.matches_played) || 0;
    return matchesPlayed > 0
      ? ((Number(row.matches_won) || 0) / matchesPlayed) * 100
      : null;
  };
  const columns = [
    ["season", "Season", "text"],
    ["player", "Player", "text"],
    ["matchesPlayed", "Matches played", "number"],
    ["gamesWon", "Games won", "number"],
    ["matchesWon", "Matches won", "number"],
    ["winRate", "Win rate", "number"],
    ["highestTeam", "Highest team", "number"],
  ];

  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">MEMBER STATS</p>
          <h1>Teams</h1>
          <p class="member-copy">
            League match results for each season. Sort by any column to compare players.
          </p>
        </div>
        <span class="stats-count">${rows.length.toLocaleString()} players</span>
      </div>
      <div class="member-panel competition-panel">
        <div class="stats-controls">
          <label>
            <span>Season</span>
            <select id="stats-season-filter">
              <option value="">All seasons</option>
              ${seasons.map((season) => `<option value="${escapeHtml(season)}" ${season === currentSeason ? "selected" : ""}>${escapeHtml(season)}</option>`).join("")}
            </select>
          </label>
          <label class="stats-search">
            <span>Find a player</span>
            <input id="stats-player-filter" type="search" placeholder="Type a name" autocomplete="off" />
          </label>
        </div>
        ${rows.length
          ? `<div class="table-wrap">
              <table
                id="competition-results-table"
                class="member-table"
                data-default-sort="matchesWon"
                data-default-direction="desc"
              >
                <thead><tr>
                  ${columns.map(([key, label, type]) => `
                    <th scope="col" data-sort-column="${key}" data-sort-type="${type}" aria-sort="${key === "matchesWon" ? "descending" : "none"}">
                      <button
                        class="stats-sort-button"
                        type="button"
                        data-sort-key="${key}"
                        data-sort-type="${type}"
                        data-default-direction="${type === "number" ? "desc" : "asc"}"
                        aria-label="Sort by ${label}"
                      >${label}<span aria-hidden="true">${key === "matchesWon" ? " ↓" : ""}</span></button>
                    </th>
                  `).join("")}
                </tr></thead>
                <tbody>
                  ${rows.map((row) => `
                    <tr
                      data-season="${escapeHtml(row.season)}"
                      data-player="${escapeHtml(row.player_name.toLowerCase())}"
                      data-player-key="${escapeHtml(row.player_key || "")}"
                      data-matches-played="${Number(row.matches_played) || 0}"
                      data-games-won="${Number(row.games_won) || 0}"
                      data-matches-won="${Number(row.matches_won) || 0}"
                      data-win-rate="${winRateFor(row) ?? 0}"
                      data-highest-team="${Number(row.highest_team) || 0}"
                    >
                      <td>${escapeHtml(row.season)}</td>
                      <td>${playerProfileLink(row.player_name, row.player_key)}</td>
                      <td>${formatNumber(row.matches_played)}</td>
                      <td>${formatNumber(row.games_won)}</td>
                      <td>${formatNumber(row.matches_won)}</td>
                      <td>${winRateFor(row) === null
                        ? "—"
                        : `<span class="team-win-rate${winRateFor(row) === 100 ? " team-win-rate-perfect" : ""}">${winRateFor(row).toFixed(1)}%</span>`}</td>
                      <td>${row.highest_team
                        ? `<span class="team-highest-team${Number(row.highest_team) === 1 ? " team-highest-team-first" : ""}">${formatOrdinal(row.highest_team)} team</span>`
                        : "—"}</td>
                    </tr>
                  `).join("")}
                </tbody>
              </table>
            </div>`
          : `<div class="stats-empty">
               <h2>Team results are not available yet</h2>
               <p>An administrator can refresh the current season’s team results from Members → Admin → Update from spreadsheets.</p>
             </div>`}
        <p id="stats-filter-empty" class="member-copy" hidden>No results match these filters.</p>
      </div>
      <p class="member-note">
        Win rate is matches won divided by matches played; players with no matches have
        no rate. A perfect 100% rate is highlighted. Match totals combine all
        Lee-On-Solent teams played for. Highest team means the strongest team (the
        lowest team number) the player appeared for during the season, regardless of
        how many matches they played for it. Team results refresh with the spreadsheet
        import.
      </p>
    </section>
  `;
}

function renderStatsActivity(activity, hasMore) {
  if (!activity.length) {
    return `
      <div class="stats-empty">
        <h3>No player changes recorded yet</h3>
        <p>Community Points, rank improvements and level changes appear here after competition results are refreshed.</p>
      </div>
    `;
  }

  return `
    <div class="table-wrap">
      <table class="member-table">
        <thead><tr>
          <th scope="col">Update</th>
          <th scope="col">Player</th>
          <th scope="col">Change</th>
          <th scope="col">Event</th>
          <th scope="col">Recorded</th>
        </tr></thead>
        <tbody>
          ${activity.map((item) => {
            const changes = [];
            const gained = Number(item.points_gained);
            const gainedCommunityPoints = Number.isFinite(gained) && gained > 0;
            if (gainedCommunityPoints) {
              changes.push(`+${formatPoints(gained)} Community Points`);
            }
            const competitions = Array.isArray(item.changed_competitions)
              ? item.changed_competitions.filter(
                  (entry) =>
                    Number(entry.points_gained) > 0 ||
                    (Array.isArray(entry.team_matches) && entry.team_matches.length > 0),
                )
              : [];
            competitions.forEach((entry) => {
              if (Array.isArray(entry.team_matches)) return;
              changes.push(
                `${competitionName(entry.competition)}: +${formatPoints(entry.points_gained)} ${competitionPointsLabel(entry.competition)}`,
              );
            });
            competitions
              .filter((entry) => Array.isArray(entry.team_matches))
              .forEach((entry) => {
                changes.push(
                  `${entry.team_matches.length} team match ${entry.team_matches.length === 1 ? "result" : "results"} added or updated`,
                );
              });
            const rankChanged = item.previous_rank !== null && item.previous_rank !== undefined &&
              item.new_rank !== null && item.new_rank !== undefined &&
              gainedCommunityPoints &&
              Number(item.new_rank) < Number(item.previous_rank);
            if (rankChanged) {
              changes.push(`Community rank #${formatNumber(item.previous_rank)} → #${formatNumber(item.new_rank)}`);
            }
            const leveledUp = item.previous_level !== null && item.previous_level !== undefined &&
              item.new_level !== null && item.new_level !== undefined &&
              Number(item.new_level) > Number(item.previous_level);
            if (leveledUp) {
              changes.push(`Level ${formatNumber(item.previous_level)} → ${formatNumber(item.new_level)}`);
            }
            if (!changes.length) return "";
            const recorded = new Date(item.created_at);
            const recordedLabel = Number.isNaN(recorded.getTime())
              ? "Date unavailable"
              : recorded.toLocaleString([], {
                  dateStyle: "medium",
                  timeStyle: "short",
                });
            return `
              <tr>
                <td>${competitions.some((entry) => Array.isArray(entry.team_matches))
                  ? "Team results updated"
                  : leveledUp
                    ? "Level up"
                    : rankChanged
                      ? "Community rank climbed"
                      : "Community Points gained"}</td>
                <td>${playerProfileLink(item.player_name, item.player_key)}</td>
                <td>${changes.map(escapeHtml).join(" · ")}</td>
                <td>${competitions.length
                  ? competitions.map((entry) => {
                      if (Array.isArray(entry.team_matches)) {
                        return `<div class="stats-activity-event"><strong>Team results · ${escapeHtml(entry.season || "Season")}</strong><ul>${entry.team_matches.map((match) => `<li>${escapeHtml(formatTeamMatchActivity(match))}</li>`).join("")}</ul></div>`;
                      }
                      const eventName = competitionName(entry.competition);
                      const eventChanges = [
                        `+${formatPoints(entry.points_gained)} ${competitionPointsLabel(entry.competition)}`,
                      ];
                      const previousSeasonRank = Number(entry.previous_rank);
                      const newSeasonRank = Number(entry.new_rank);
                      if (
                        Number.isInteger(previousSeasonRank) &&
                        Number.isInteger(newSeasonRank) &&
                        newSeasonRank > 0 &&
                        newSeasonRank < previousSeasonRank
                      ) {
                        eventChanges.push(
                          `${entry.season || "Season"} rank #${formatNumber(previousSeasonRank)} → #${formatNumber(newSeasonRank)}`,
                        );
                      }
                      const previousAllTimeRank = Number(entry.all_time_previous_rank);
                      const newAllTimeRank = Number(entry.all_time_new_rank);
                      if (
                        Number.isInteger(previousAllTimeRank) &&
                        Number.isInteger(newAllTimeRank) &&
                        newAllTimeRank > 0 &&
                        newAllTimeRank < previousAllTimeRank
                      ) {
                        eventChanges.push(
                          `All-time rank #${formatNumber(previousAllTimeRank)} → #${formatNumber(newAllTimeRank)}`,
                        );
                      }
                      return `<div class="stats-activity-event"><strong>${escapeHtml(eventName)}</strong><span>${eventChanges.map(escapeHtml).join(" · ")}</span></div>`;
                    }).join("")
                  : "—"}</td>
                <td>${escapeHtml(recordedLabel)}</td>
              </tr>
            `;
          }).join("")}
        </tbody>
      </table>
    </div>
    ${hasMore ? `
      <button class="button button-outline stats-activity-load-more" type="button" ${overviewActivityLoading ? "disabled" : ""}>
        ${overviewActivityLoading ? "Loading updates…" : "Load 100 more"}
      </button>
    ` : '<p class="member-note">You are viewing the complete update history.</p>'}
    ${overviewActivityError ? `<p class="member-error" role="status">${escapeHtml(overviewActivityError)}</p>` : ""}
  `;
}

function renderOverview(stats, leaderboard, activity, hasMoreActivity) {
  const competitions = new Set(stats.map((row) => row.competition_id));

  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">THE COMMUNITY SCOREBOARD</p>
          <h1>Competition stats</h1>
          <p class="member-copy">
            Competition results and player progress from the historic squash
            community records.
          </p>
        </div>
      </div>
      <div class="stats-summary-grid">
        <article class="member-panel stats-summary-card">
          <span>RESULTS</span><strong>${stats.length.toLocaleString()}</strong>
          <small>Available to signed-in members</small>
        </article>
        <article class="member-panel stats-summary-card">
          <span>COMPETITIONS</span><strong>${competitions.size.toLocaleString()}</strong>
          <small>With imported results</small>
        </article>
        <article class="member-panel stats-summary-card">
          <span>PLAYERS</span><strong>${leaderboard.length.toLocaleString()}</strong>
          <small>On the Community Points leaderboard</small>
        </article>
      </div>
      <div class="member-panel stats-table-panel">
        <div class="stats-section-heading"><h2>Player progress history</h2><span>${activity.length.toLocaleString()} updates</span></div>
        <p class="member-copy">Community Points earned, related rank improvements and level-ups recorded when spreadsheet results are refreshed. Updates are shown newest first.</p>
        ${renderStatsActivity(activity, hasMoreActivity)}
      </div>
      <p class="member-note">
        The member site displays imported results using each member’s name-sharing
        choice. The original Google spreadsheets are separately published and
        may remain accessible outside this site until their sharing settings
        are changed.
      </p>
    </section>
  `;
}

async function renderLeaderboard(supabase) {
  const { data: leaderboard, error } = await supabase.rpc(
    "community_leaderboard_recent_points",
  );
  if (error) {
    console.error("Leaderboard load failed:", error.message);
    throw new Error("The leaderboard could not be loaded. Please check that migration 022 has been applied.");
  }
  const rows = [...(leaderboard || [])].sort(
    (left, right) => Number(left.rank) - Number(right.rank),
  );
  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">COMMUNITY SCOREBOARD</p>
          <h1>Leaderboard</h1>
          <p class="member-copy">Search for a player or sort by Community Points gained in the rolling 7-day or 30-day period. Recent gains are recorded when spreadsheet results are refreshed.</p>
        </div>
        <span class="stats-count">${rows.length.toLocaleString()} players</span>
      </div>
      <div class="stats-controls">
        <label class="stats-search">
          <span>Find a player</span>
          <input id="stats-player-filter" type="search" placeholder="Type a name" autocomplete="off" />
        </label>
      </div>
      <div class="member-panel stats-table-panel">
        <div class="table-wrap">
          <table
            id="competition-results-table"
            class="member-table"
            data-default-sort="rank"
            data-default-direction="asc"
          >
            <thead><tr>
              ${[
                ["rank", "Community rank", "number", "asc"],
                ["player", "Player", "text", "asc"],
                ["level", "Level", "number", "desc"],
                ["total", "Community Points", "number", "desc"],
                ["week", "Community Points gained (7 days)", "number", "desc"],
                ["month", "Community Points gained (30 days)", "number", "desc"],
              ].map(([key, label, type, direction]) => `
                <th scope="col" data-sort-column="${key}" data-sort-type="${type}" aria-sort="${key === "rank" ? "ascending" : "none"}">
                  <button class="stats-sort-button" type="button" data-sort-key="${key}" data-sort-type="${type}" data-default-direction="${direction}" aria-label="Sort by ${label}">
                    ${label}<span aria-hidden="true">${key === "rank" ? " ↑" : ""}</span>
                  </button>
                </th>
              `).join("")}
            </tr></thead>
            <tbody>
              ${rows.map((row) => `
                <tr
                  data-player-key="${escapeHtml(row.player_key || "")}"
                  data-rank="${escapeHtml(row.rank ?? 999999)}"
                  data-player="${escapeHtml(String(row.player_name || "").toLowerCase())}"
                  data-level="${escapeHtml(row.level ?? 0)}"
                  data-total="${escapeHtml(row.total_points ?? 0)}"
                  data-week="${escapeHtml(row.points_last_week ?? 0)}"
                  data-month="${escapeHtml(row.points_last_month ?? 0)}"
                >
                  <td>${escapeHtml(row.rank == null ? "—" : `#${row.rank}`)}</td>
                  <td>${playerProfileLink(row.player_name, row.player_key)}</td>
                  <td>${escapeHtml(row.level)}</td>
                  <td>${formatPoints(row.total_points)}</td>
                  <td>${formatPoints(row.points_last_week)}</td>
                  <td>${formatPoints(row.points_last_month)}</td>
                </tr>
              `).join("")}
            </tbody>
          </table>
        </div>
        <p id="stats-filter-empty" class="member-copy" hidden>No players match your search.</p>
      </div>
      <p class="member-note">
        Weekly and monthly gains include positive point changes recorded during
        spreadsheet refreshes in the rolling 7- and 30-day periods. Members who
        hide their name remain anonymous; their results and points are not removed.
      </p>
    </section>
  `;
}

async function renderProfiles(supabase) {
  if (activePlayerProfileKey) {
    return renderPlayerProfile(
      supabase,
      activePlayerProfileKey,
      showAllProfileShouts,
    );
  }

  const profiles = await loadView(supabase, "member_player_profiles");
  const profileCards = profiles
    .sort((left, right) => Number(left.rank) - Number(right.rank))
    .map((profile) => {
      const byCompetition = new Map();
      (profile.results || []).forEach((result) => {
        const seasons = byCompetition.get(result.competition) || [];
        seasons.push(result);
        byCompetition.set(result.competition, seasons);
      });

      return `
        <details class="profile-card">
          <summary>
            <span class="profile-rank">#${escapeHtml(profile.rank ?? "—")}</span>
            <span class="profile-player">
              <strong>${playerProfileLink(profile.player_name, profile.player_key)}</strong>
              <small>Level ${escapeHtml(profile.level)} · ${formatPoints(profile.total_points)} Community Points</small>
            </span>
            <span class="profile-open" aria-hidden="true">＋</span>
          </summary>
          <div class="profile-results">
            ${
              byCompetition.size
                ? [...byCompetition.entries()]
                    .map(
                      ([competition, competitionResults]) => `
                        <section>
                          <h3>${escapeHtml(competition)}</h3>
                          ${renderTable(
                            competitionResults,
                            ["Season", "Season rank", "All-time rank", "Community Points"],
                            (result) => [
                              result.season,
                              result.season_rank ?? "—",
                              result.all_time_rank ?? "—",
                              formatPoints(result.points),
                            ],
                          )}
                        </section>
                      `,
                    )
                    .join("")
                : '<p class="member-copy">No competition history is connected yet.</p>'
            }
          </div>
        </details>
      `;
    })
    .join("");

  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">PLAYER DIRECTORY</p>
          <h1>Player Profiles</h1>
          <p class="member-copy">Explore the history and progress of players who have chosen to show their name.</p>
        </div>
        <span class="stats-count">${profiles.length.toLocaleString()} profiles</span>
      </div>
      ${
        profileCards
          ? `<div class="profile-directory">${profileCards}</div>`
          : `<div class="stats-empty">
               <span class="stats-empty-mark" aria-hidden="true">03</span>
               <h2>Player profiles will appear here</h2>
               <p>Profiles are shown after the historic competition data is imported and a linked member has chosen to show their name.</p>
             </div>`
      }
    </section>
  `;
}

export async function renderStatsPage(supabase, page) {
  if (page.id !== "stats-overview") {
    overviewActivityRows = null;
    overviewActivityHasMore = false;
    overviewActivityError = "";
  }
  try {
    if (page.id === "leaderboard" && activePlayerProfileKey) {
      return await renderPlayerProfile(
        supabase,
        activePlayerProfileKey,
        showAllProfileShouts,
        showAllProfileActivity,
      );
    }

    if (page.id === "stats-overview") {
      const [stats, leaderboard] = await Promise.all([
        loadView(supabase, "member_competition_stats"),
        loadView(supabase, "member_leaderboard"),
      ]);
      if (overviewActivityRows === null) {
        const activityResult = await supabase.rpc(
          "community_recent_stats_activity",
          { limit_count: overviewActivityFetchSize, offset_count: 0 },
        );
        if (activityResult.error) {
          console.error("Recent stats activity load failed:", activityResult.error.message);
          throw new Error("Recent stats activity could not be loaded. Please check that migration 021 has been applied.");
        }
        const fetchedRows = activityResult.data || [];
        overviewActivityHasMore = fetchedRows.length > overviewActivityPageSize;
        overviewActivityRows = fetchedRows.slice(0, overviewActivityPageSize);
      }
      return renderOverview(
        stats,
        leaderboard,
        overviewActivityRows,
        overviewActivityHasMore,
      );
    }

    if (page.id === "leaderboard") {
      return await renderLeaderboard(supabase);
    }

    if (page.id === "points") {
      return renderCommunityPointsPage();
    }
    if (page.id === "teams") {
      return await renderTeamsPage(supabase);
    }

    const rows = await loadView(supabase, "member_competition_stats");
    const competitionRows = rows.filter(
      (row) => row.competition_id === pageCompetitionIds[page.id],
    );
    if (!competitionRows.length) {
      return `
        <section class="stats-results">
          <div class="stats-page-heading">
            <div>
              <p class="member-eyebrow">MEMBER STATS</p>
              <h1>${escapeHtml(page.label)}</h1>
              <p class="member-copy">This competition’s historic results have not been imported yet.</p>
            </div>
          </div>
          <div class="stats-empty">
            <span class="stats-empty-mark" aria-hidden="true">01</span>
            <h2>Results are being connected</h2>
            <p>Once imported, this page will show all seasons, competition placings, and player results from the historic spreadsheet.</p>
          </div>
        </section>
      `;
    }
    return renderCompetitionRows(
      competitionRows,
      page.id === "wednesday-handicap",
    );
  } catch (error) {
    return renderError(error.message);
  }
}

export function connectStatsActivityControls(supabase, onChange) {
  const button = document.querySelector(".stats-activity-load-more");
  if (!button || overviewActivityLoading) return;

  button.addEventListener("click", async () => {
    if (overviewActivityLoading || !overviewActivityHasMore) return;
    overviewActivityLoading = true;
    overviewActivityError = "";
    button.disabled = true;
    button.textContent = "Loading updates…";

    try {
      const { data, error } = await supabase.rpc(
        "community_recent_stats_activity",
        {
          limit_count: overviewActivityFetchSize,
          offset_count: overviewActivityRows.length,
        },
      );
      if (error) throw error;

      const fetchedRows = data || [];
      overviewActivityRows.push(...fetchedRows.slice(0, overviewActivityPageSize));
      overviewActivityHasMore = fetchedRows.length > overviewActivityPageSize;
    } catch (error) {
      console.error("Loading more stats activity failed:", error);
      overviewActivityError =
        "More progress updates could not be loaded. Check your connection and try again.";
    } finally {
      overviewActivityLoading = false;
      await onChange();
    }
  });
}

export function setActivePlayerProfile(playerKey) {
  activePlayerProfileKey = playerKey;
  showAllProfileShouts = false;
  showAllProfileActivity = false;
}

export function setPlayerProfileShoutsExpanded(expanded) {
  showAllProfileShouts = expanded;
}

export function setPlayerProfileActivityExpanded(expanded) {
  showAllProfileActivity = expanded;
}

export function connectStatsPageControls(supabase, onImportCompleted) {
  const importButton = document.querySelector("#import-stats-button");
  const status = document.querySelector("#import-stats-status");
  if (!importButton || !status) return;

  const setStatus = (message, state = "progress") => {
    status.textContent = message;
    status.dataset.state = state;
    status.hidden = !message;
  };

  importButton.addEventListener("click", async () => {
    importButton.disabled = true;
    const originalButtonLabel = importButton.textContent.trim();
    importButton.textContent = "Reading spreadsheets…";
    setStatus(
      "Step 1 of 3: Reading the competition spreadsheets. After they are saved, the site will separately scrape LeagueMaster for this season's player and match results.",
    );
    try {
      const result = await importCompetitionData(supabase, (message) => {
        importButton.textContent = "Saving spreadsheets…";
        setStatus(`Step 1 of 3: ${message}`);
      });
      let teamRefreshMessage;
      try {
        importButton.textContent = "Scraping LeagueMaster…";
        setStatus(
          "Step 2 of 3: Spreadsheet results are saved. Scraping the current-season player pages and match fixtures from LeagueMaster. This may take a few minutes; previous Teams data stays in place until the complete scrape succeeds.",
        );
        const { data: teamResult, error: teamError } =
          await supabase.functions.invoke("refresh-team-stats");
        if (teamError || !teamResult?.season || !teamResult?.playerCount) {
          if (teamError) {
            console.error("Team stats refresh failed:", teamError.message);
            let detail = teamError.message;
            if (teamError.context instanceof Response) {
              const errorBody = await teamError.context
                .clone()
                .json()
                .catch(() => null);
              if (typeof errorBody?.error === "string") {
                detail = errorBody.error;
              } else if (typeof errorBody?.message === "string") {
                detail = errorBody.message;
              }
            }
            teamRefreshMessage =
              `LeagueMaster scrape failed: ${detail}. Check that the latest refresh-team-stats Edge Function is deployed and migrations 032 and 033 are applied. The last saved team results have been kept.`;
          } else {
            console.error("Team stats refresh returned incomplete data:", teamResult);
            teamRefreshMessage =
              `LeagueMaster scrape returned incomplete data (${JSON.stringify(teamResult)}). Check the deployed refresh-team-stats Edge Function; the last saved team results have been kept.`;
          }
        } else {
          teamRefreshMessage =
            `Teams refreshed for ${teamResult.season} (${Number(teamResult.playerCount).toLocaleString()} players, ${Number(teamResult.matchCount || 0).toLocaleString()} match records).`;
        }
      } catch (error) {
        console.error("Team stats refresh failed:", error);
        teamRefreshMessage =
          `LeagueMaster scrape could not complete: ${error instanceof Error ? error.message : String(error)}. Check the deployed refresh-team-stats Edge Function and migrations 032 and 033; the last saved team results have been kept.`;
      }
      const completionMessage =
        `Updated ${result.resultCount.toLocaleString()} results for ${result.playerCount.toLocaleString()} players from ${result.sheetCount} spreadsheet tabs.`;
      overviewActivityRows = null;
      overviewActivityHasMore = false;
      overviewActivityError = "";
      importButton.textContent = "Refreshing page data…";
      setStatus(`Step 3 of 3: ${completionMessage} ${teamRefreshMessage}`);
      await onImportCompleted();
      const refreshedStatus = document.querySelector("#import-stats-status");
      if (refreshedStatus) {
        refreshedStatus.textContent = `${completionMessage} ${teamRefreshMessage}`;
        refreshedStatus.dataset.state =
          teamRefreshMessage.startsWith("Teams refreshed") ? "success" : "warning";
        refreshedStatus.hidden = false;
      }
    } catch (error) {
      setStatus(
        `Spreadsheet update failed: ${error instanceof Error ? error.message : String(error)}`,
        "error",
      );
      console.error("Competition data update failed:", error);
    } finally {
      importButton.disabled = false;
      if (importButton.isConnected) {
        importButton.textContent = originalButtonLabel;
      } else {
        const currentButton = document.querySelector("#import-stats-button");
        if (currentButton) {
          currentButton.disabled = false;
          currentButton.textContent = originalButtonLabel;
        }
      }
    }
  });
}
