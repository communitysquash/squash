import { escapeHtml, playerProfileLink } from "../../../shared/html.js";
import { loadRows } from "../../../shared/data.js";
import { renderPlayerProfile } from "./player-profile.js";
import { renderCommunityPointsPage } from "./points-formula.js";
import {
  loadViewerClubs,
  renderStatsOverviewPage,
} from "./overview.js";
import {
  competitionPointsLabel,
} from "../competition-points.js";

let activePlayerProfileKey = null;
let activeScorecardKey = null;
let showAllProfileShouts = false;
let showAllProfileActivity = false;

const pageCompetitionIds = {
  "box-leagues": "boxleagues",
  "generation-cup": "generationcup",
  "junior-handicap": "juniorclubnight",
  "racketball-handicap": "racketballclubnight",
  "squash-levels-team-challenge": "sltc",
  "wednesday-handicap": "peteroberts",
  teams: "teams",
};

const competitionStatsOrder = ["result_id"];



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



async function loadView(supabase, view, select = "*", orderBy = [], eq = null) {
  return loadRows(supabase, view, { select, orderBy, eq });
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

function renderCompetitionRows(rows, isWednesdayHandicap = false, options = {}) {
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
      ${
        options.heading === false
          ? ""
          : `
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
      </div>`
      }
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
          <label>
            <span>Personalisation</span>
            <select id="stats-personalisation-filter">
              <option value="" selected>All players</option>
              <option value="friends">Friends</option>
            </select>
          </label>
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
                          <tr data-season="${escapeHtml(row.season)}" data-player="${escapeHtml(row.player_name.toLowerCase())}" data-player-key="${escapeHtml(row.player_key || "")}" data-season-rank="${escapeHtml(row.season_rank ?? "")}" data-all-time-rank="${escapeHtml(row.all_time_rank ?? "")}">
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
  const rows = (await loadView(supabase, "member_team_stats"))
    .filter((row) => Number(row.matches_played) >= 1);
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
  const clubLabels = { lee: "Lee", abshot: "Abshot" };
  const clubOf = (row) => row.club_id || "lee";
  const clubsPresent = [...new Set(rows.map(clubOf))].sort((left, right) => {
    const order = { lee: 0, abshot: 1 };
    return (order[left] ?? 99) - (order[right] ?? 99) || left.localeCompare(right);
  });
  // Default the club filter to the signed-in player's own clubs, as
  // on the overview: one club selects it, several use "My clubs",
  // and no team-club tags defaults to Lee on this page.
  const viewerTeamClubs = (await loadViewerClubs(supabase)
    .catch(() => []))
    .filter((club) => clubsPresent.includes(club));
  const defaultClubValue =
    viewerTeamClubs.length === 1
      ? viewerTeamClubs[0]
      : viewerTeamClubs.length > 1
        ? "mine"
        : clubsPresent.includes("lee")
          ? "lee"
          : "";
  const matchesDefaultClub = (row) =>
    !defaultClubValue ||
    (defaultClubValue === "mine"
      ? viewerTeamClubs.includes(clubOf(row))
      : clubOf(row) === defaultClubValue);
  const columns = [
    ["season", "Season", "text"],
    ["player", "Player", "text"],
    ["club", "Club", "text"],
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
      </div>
      <div class="member-panel competition-panel">
        <div class="team-competition-tabs" role="tablist" aria-label="Team competitions">
          <button type="button" role="tab" aria-controls="competition-results-table" aria-selected="true" data-team-competition="all">All</button>
          <button type="button" role="tab" aria-controls="competition-results-table" aria-selected="false" data-team-competition="main">Main</button>
          <button type="button" role="tab" aria-controls="competition-results-table" aria-selected="false" data-team-competition="ladies">Ladies</button>
          <button type="button" role="tab" aria-controls="competition-results-table" aria-selected="false" data-team-competition="racketball">Racketball</button>
          <span class="stats-count" id="teams-player-count">${rows.filter((row) => (row.competition_id === "main" || row.competition_id === "ladies" || !row.competition_id) && matchesDefaultClub(row)).length.toLocaleString()} players</span>
        </div>
        <div class="stats-controls">
          <label>
            <span>Season</span>
            <select id="stats-season-filter">
              <option value="">All seasons</option>
              ${seasons.map((season) => `<option value="${escapeHtml(season)}" ${season === currentSeason ? "selected" : ""}>${escapeHtml(season)}</option>`).join("")}
            </select>
          </label>
          <label>
            <span>Club</span>
            <select id="stats-club-filter" data-viewer-clubs="${escapeHtml(viewerTeamClubs.join(","))}">
              <option value=""${!defaultClubValue ? " selected" : ""}>All clubs</option>
              ${viewerTeamClubs.length > 1 ? `<option value="mine"${defaultClubValue === "mine" ? " selected" : ""}>My clubs</option>` : ""}
              ${clubsPresent.map((club) => `<option value="${escapeHtml(club)}"${club === defaultClubValue ? " selected" : ""}>${escapeHtml(clubLabels[club] || club)}</option>`).join("")}
            </select>
          </label>
          <label>
            <span>Personalisation</span>
            <select id="stats-personalisation-filter">
              <option value="" selected>All players</option>
              <option value="friends">Friends</option>
            </select>
          </label>
          <label class="stats-search">
            <span>Find a player</span>
            <input id="stats-player-filter" type="search" placeholder="Type a name" autocomplete="off" />
          </label>
        </div>
        <div class="table-wrap">
          <table
            id="competition-results-table"
            class="member-table"
            data-default-sort="matchesWon"
            data-default-direction="desc"
            data-team-competition="all"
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
                  data-competition="${escapeHtml(row.competition_id || "main")}"
                  data-club="${escapeHtml(clubOf(row))}"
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
                  <td><span class="stats-club-badge">${escapeHtml(clubLabels[clubOf(row)] || clubOf(row))}</span></td>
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
        </div>
        <p id="stats-filter-empty" class="member-copy" hidden>No results match these filters.</p>
      </div>
      <p class="member-note">
        Win rate is matches won divided by matches played; players with no matches have
        no rate. A perfect 100% rate is highlighted. Highest team means the strongest
        team the player appeared for during the season, regardless of how many matches
        they played for it.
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

async function renderSltcPage(supabase, rows, profile = null) {
  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">MEMBER STATS</p>
          <h1>Squash Levels Team Challenge</h1>
          <p class="member-copy">Every player's points below. Team standings live on the Groups page.</p>
          ${profile ? `<p><button type="button" class="button button-primary" data-page-id="sltc-enter-results">Enter results</button> <button type="button" class="button button-outline" data-page-id="sltc-scorecards">View SLTC scorecards</button> <button type="button" class="button button-outline" data-page-id="sltc-export-queue">SquashLevels export queue</button></p>` : ""}
        </div>
        <span class="stats-count">${rows.length.toLocaleString()} results</span>
      </div>
      <h2 class="sltc-player-heading">Player points</h2>
      ${renderCompetitionRows(rows, false, { heading: false })}
    </section>`;
}

function parseSltcGameScores(text, targetScore) {
  const parts = String(text || "")
    .split(/[,;]/)
    .map((part) => part.trim())
    .filter(Boolean);
  if (!parts.length) {
    throw new Error("Enter the game scores, like 11-9, 8-11, 11-7.");
  }
  return parts.map((part) => {
    const match = part.match(/^(\d+)\s*-\s*(\d+)$/);
    if (!match) {
      throw new Error(`"${part}" isn't a game score — use pairs like 11-9.`);
    }
    const player = Number(match[1]);
    const opponent = Number(match[2]);
    return { player, opponent };
  });
}

function formatSltcGameScores(games) {
  return (games || []).map((game) => `${game.player}-${game.opponent}`).join(", ");
}

function scorecardDateLabel(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleDateString([], { dateStyle: "medium" });
}

function scorecardTeamHeadHtml(team) {
  return `
          <p class="sltc-scorecard-team-head">
            <span class="sltc-placement sltc-placement-${team.placement ?? "none"}">${team.placement ?? "—"}</span>
            <span class="sltc-scorecard-team-name">
              ${
                team.group_id
                  ? `<button type="button" class="group-card-title" data-group-profile-open="${escapeHtml(team.group_id)}">${escapeHtml(team.team_name || "Team")}</button>`
                  : `<strong>${escapeHtml(team.team_name || "Team")}</strong>`
              }
            </span>
            <span class="sltc-team-points">${team.points != null ? `${formatPoints(team.points)} pts` : "No games recorded yet"}</span>
          </p>`;
}

async function renderSltcScorecardsPage(supabase, profile) {
  const isAdmin = profile?.role === "admin";
  let standings = [];
  let scorecards = [];
  const [standingsResult, scorecardsResult] = await Promise.all([
    supabase
      .rpc("community_sltc_team_standings")
      .then((result) => result, () => ({ data: null, error: true })),
    supabase
      .rpc("community_sltc_scorecards")
      .then((result) => result, () => ({ data: null, error: true })),
  ]);
  if (!standingsResult.error) standings = standingsResult.data || [];
  if (!scorecardsResult.error) scorecards = scorecardsResult.data || [];

  const playerFieldsHtml = (player, pointsRequired, editable = isAdmin) => `
                        <label><span>Player</span><input name="player_name" type="text" maxlength="120" required value="${escapeHtml(player.name || "")}"${editable ? "" : " disabled"} /></label>
                        <label><span>Points</span><input name="points" type="number" step="any" min="-1000" max="1000" value="${player.points != null ? escapeHtml(player.points) : ""}" placeholder="Points"${pointsRequired ? " required" : ""}${editable ? "" : " disabled"} /></label>
                        <label><span>Won</span><input name="won" type="number" min="0" max="10000" value="${player.won != null ? escapeHtml(player.won) : ""}" placeholder="Won"${editable ? "" : " disabled"} /></label>
                        <label><span>Played</span><input name="played" type="number" min="0" max="10000" value="${player.played != null ? escapeHtml(player.played) : ""}" placeholder="Played"${editable ? "" : " disabled"} /></label>`;

  const gameHtml = (game, editable = isAdmin, teamsForSelect = null) => {
    const scoreText = game.games?.length
      ? `${escapeHtml(formatSltcGameScores(game.games))} · ${escapeHtml(formatPoints(game.points))} pt${Number(game.points) === 1 ? "" : "s"}`
      : `${escapeHtml(formatPoints(game.points))} pts`;
    const summary = `<span><strong>${escapeHtml(game.player)}</strong>${game.player_team ? ` (${escapeHtml(game.player_team)})` : ""} v ${escapeHtml(game.opponent)}${game.opponent_team ? ` (${escapeHtml(game.opponent_team)})` : ""} — <span data-scorecard-score-text>${scoreText}</span>${game.player_won === true ? " · Won" : game.player_won === false ? " · Lost" : ""}</span>`;
    if (!editable) {
      return `
                    <li>${summary}</li>`;
    }
    return `
                    <li>
                      ${summary}
                      <button type="button" class="button button-outline" data-scorecard-inline-toggle="${escapeHtml(game.match_score_id)}">Edit</button>
                      <span data-scorecard-inline-editor="${escapeHtml(game.match_score_id)}" hidden>
                        <input data-scorecard-inline-player-name type="text" maxlength="120" value="${escapeHtml(game.player || "")}" aria-label="Player name" />
                        <input data-scorecard-inline-opponent-name type="text" maxlength="120" value="${escapeHtml(game.opponent || "")}" aria-label="Opponent name" />
                        <select data-scorecard-inline-entry aria-label="Player 1 team">${(teamsForSelect || []).map((team) => `<option value="${escapeHtml(team.entry_id)}"${team.entry_id === game.entry_id ? " selected" : ""}>${escapeHtml(team.team_name || "Team")}</option>`).join("")}</select>
                        <input data-scorecard-inline-input type="text" value="${escapeHtml(formatSltcGameScores(game.games))}" placeholder="11-9, 8-11" aria-label="Game scores" />
                        <select data-scorecard-inline-opponent-entry aria-label="Opponent team"><option value="">Opponent team (keep)</option>${(teamsForSelect || []).map((team) => `<option value="${escapeHtml(team.entry_id)}"${team.entry_id === game.opponent_entry_id ? " selected" : ""}>${escapeHtml(team.team_name || "Team")}</option>`).join("")}</select>
                        <button type="button" class="button button-primary" data-scorecard-inline-save="${escapeHtml(game.match_score_id)}" data-player-name="${escapeHtml(game.player || "")}" data-opponent-name="${escapeHtml(game.opponent || "")}">Save</button>
                        <button type="button" class="button button-outline" data-scorecard-inline-cancel="${escapeHtml(game.match_score_id)}">Cancel</button>
                        <button type="button" class="button button-outline" data-scorecard-remove="${escapeHtml(game.match_score_id)}">Remove</button>
                      </span>
                    </li>`;
  };

  const eventSeasons = new Set(
    scorecards.map((card) => card.season).filter(Boolean),
  );

  const olderSeasons = [
    ...new Set(
      standings
        .filter((row) => !eventSeasons.has(row.season))
        .map((row) => row.season),
    ),
  ].sort((a, b) => a.localeCompare(b));

  const options = [
    ...olderSeasons.map((season) => ({
      key: `season:${season}`,
      label: season,
      type: "season",
      season,
    })),
    ...scorecards.map((card) => ({
      key: `event:${card.event_id}`,
      label: scorecardDateLabel(card.starts_at),
      type: "event",
      card,
    })),
  ];
  const defaultKey =
    options.find((option) => option.type === "event")?.key ||
    options[0]?.key ||
    "";
  const selectedKey = options.some((option) => option.key === activeScorecardKey)
    ? activeScorecardKey
    : defaultKey;
  activeScorecardKey = selectedKey || null;

  const panelsHtml = options
    .map((option) => {
      if (option.type === "season") {
        const rows = standings
          .filter((row) => row.season === option.season)
          .sort((a, b) => (a.placement ?? 999) - (b.placement ?? 999));
        return `
      <section class="member-panel" data-scorecard-panel="${escapeHtml(option.key)}"${option.key === selectedKey ? "" : " hidden"}>
        <h2>${escapeHtml(option.season)} scorecard</h2>
        <p class="member-copy">Older season teams ranked below, with the players held in the database. No match-by-match games were recorded for this season${isAdmin ? " — fill in missing player points or played counts below and they save straight to the database" : ""}.</p>
        ${rows
          .map((row) => {
            const seasonPlayers =
              Array.isArray(row.squad_points) && row.squad_points.length
                ? row.squad_points.map((player) => ({
                    name: player.name,
                    points: player.points ?? null,
                    played: player.played ?? null,
                    won: player.won ?? null,
                  }))
                : (row.squad_names || []).map((name) => ({
                    name,
                    points: null,
                    played: null,
                  }));
            return `
        <div class="sltc-scorecard-team">
          ${scorecardTeamHeadHtml(row)}
          ${
            seasonPlayers.length
              ? `<p class="member-note"><strong>Players:</strong></p><ul class="sltc-scorecard-games">${seasonPlayers
                  .map(
                    (player) => `
                    <li>${
                      isAdmin
                        ? `<form data-scorecard-season-player-form data-season="${escapeHtml(option.season)}" data-team-name="${escapeHtml(row.team_name)}" class="sltc-scorecard-edit-form">${playerFieldsHtml(player, false)}<button type="submit" class="button button-primary">Save</button></form>`
                        : `<div class="sltc-scorecard-edit-form">${playerFieldsHtml(player, false)}</div>`
                    }</li>`,
                  )
                  .join("")}</ul>`
              : `<p class="member-note">No players recorded.</p>`
          }
          <p class="member-note">${formatPoints(row.points)} pts this season · no matches recorded.</p>
          ${
            isAdmin
              ? `
          <form data-scorecard-season-player-form data-season="${escapeHtml(option.season)}" data-team-name="${escapeHtml(row.team_name)}" class="sltc-scorecard-edit-form">
            <label><span>Player name</span><input name="player_name" type="text" maxlength="120" required placeholder="New player name" /></label>
            <label><span>Points</span><input name="points" type="number" step="any" min="-1000" max="1000" required placeholder="Points" /></label>
            <label><span>Played</span><input name="played" type="number" min="0" max="10000" placeholder="Matches played" /></label>
            <button type="submit" class="button button-outline">Add player</button>
          </form>`
              : ""
          }
        </div>`;
          })
          .join("")}
      </section>`;
      }

      const card = option.card;
      const teams = Array.isArray(card.teams) ? card.teams : [];
      const hasMatches = teams.some(
        (team) => (team.games || []).length > 0,
      );
      const seenFixtures = new Set();
      const fixtures = [];
      for (const team of teams) {
        for (const game of team.games || []) {
          const namesKey = [game.player, game.opponent].sort().join(" v ");
          const gamesKey = (game.games || [])
            .map((single) =>
              [
                Math.min(single.player, single.opponent),
                Math.max(single.player, single.opponent),
              ].join("-"),
            )
            .sort()
            .join(",");
          const key = `${namesKey} :: ${gamesKey}`;
          if (!seenFixtures.has(key)) {
            seenFixtures.add(key);
            fixtures.push(game);
          }
        }
      }
      return `
      <section class="member-panel" data-scorecard-panel="${escapeHtml(option.key)}"${option.key === selectedKey ? "" : " hidden"}>
        <h2>${escapeHtml(card.title)} — ${escapeHtml(scorecardDateLabel(card.starts_at))}</h2>
        <p class="member-copy">${card.season ? `${escapeHtml(card.season)} · ` : ""}${teams.length ? `${teams.length} team${teams.length === 1 ? "" : "s"} entered below, ranked by points.` : "No teams entered for this event yet."}</p>
        ${isAdmin && card.starts_at >= "2026-09-01" ? `<p><button type="button" class="button button-outline" data-compute-event="${escapeHtml(card.event_id)}">Compute this stage</button></p>` : ""}
        ${teams
          .map((team) => {
            const players = Array.isArray(team.players) ? team.players : [];
            const games = Array.isArray(team.games) ? team.games : [];
            if (hasMatches) {
              return `
        <div class="sltc-scorecard-team">
          ${scorecardTeamHeadHtml(team)}
          ${
            players.length
              ? `<div class="sltc-player-boxes">${players
                  .map(
                    (player) => `
            <div class="sltc-player-box">
              <div class="sltc-scorecard-edit-form">${playerFieldsHtml(player, true, false)}</div>
            </div>`,
                  )
                  .join("")}</div>`
              : `<p class="member-note">No players recorded for this team yet.</p>`
          }
        </div>`;
            }
            return `
        <div class="sltc-scorecard-team">
          ${scorecardTeamHeadHtml(team)}
          ${
            players.length
              ? `<p class="member-note"><strong>Players:</strong></p><ul class="sltc-scorecard-games">${players
                  .map(
                    (player) => `
                    <li>${
                      isAdmin
                        ? `<form data-scorecard-player-stat-form data-entry-id="${escapeHtml(team.entry_id)}" class="sltc-scorecard-edit-form">${playerFieldsHtml(player, true)}<button type="submit" class="button button-primary">Save</button></form>`
                        : `<div class="sltc-scorecard-edit-form">${playerFieldsHtml(player, true)}</div>`
                    }</li>`,
                  )
                  .join("")}</ul>`
              : `<p class="member-note">No players recorded for this team yet.</p>`
          }
          ${
            games.length
              ? `<p class="member-note"><strong>Matches played:</strong></p><ul class="sltc-scorecard-games">${games.map((game) => gameHtml(game, false)).join("")}</ul>`
              : players.some((player) => player.points != null)
                ? `<p class="member-note">Player totals entered for this night — no match-by-match games recorded.</p>`
                : `<p class="member-note">No matches recorded yet.</p>`
          }
          ${
            games.length && players.some((player) => player.won != null)
              ? `<p class="member-note"><strong>Match data:</strong></p><ul class="sltc-scorecard-games">${players
                  .filter((player) => player.won != null)
                  .map(
                    (player) => `
                    <li><span><strong>${escapeHtml(player.name)}</strong>
                    <small>Played ${escapeHtml(player.played ?? 0)} · Won ${escapeHtml(player.won)} · Games won ${escapeHtml(player.points ?? 0)} · Points ${escapeHtml(player.points ?? 0)}</small></span></li>`,
                  )
                  .join("")}</ul>`
              : ""
          }
          ${
            isAdmin
              ? `
          <form data-scorecard-add-form data-event-id="${escapeHtml(card.event_id)}" data-entry-id="${escapeHtml(team.entry_id)}" class="sltc-scorecard-edit-form">
            <label><span>Player name</span><input name="player_name" type="text" maxlength="120" required placeholder="Who played" /></label>
            <label><span>Opponent name</span><input name="opponent_name" type="text" maxlength="120" required placeholder="Who they played" /></label>
            <label><span>Game scores</span><input name="game_scores" type="text" required placeholder="11-9, 8-11, 11-7" /></label>
            <button type="submit" class="button button-outline">Add match</button>
          </form>
          <form data-scorecard-player-stat-form data-entry-id="${escapeHtml(team.entry_id)}" class="sltc-scorecard-edit-form">
            <label><span>Player name</span><input name="player_name" type="text" maxlength="120" required placeholder="New player name" /></label>
            <label><span>Points</span><input name="points" type="number" step="any" min="-1000" max="1000" required /></label>
            <label><span>Played</span><input name="played" type="number" min="0" max="10000" placeholder="Matches played" /></label>
            <button type="submit" class="button button-outline">Add player</button>
          </form>
          <p class="member-note">Add a player with their totals for this night, or save over a name above to correct it.</p>`
              : ""
          }
        </div>`;
          })
          .join("")}
        ${
          hasMatches
            ? `<p class="member-note"><strong>Matches:</strong></p><ul class="sltc-scorecard-games">${fixtures
                .map((game) => gameHtml(game, isAdmin, teams))
                .join("")}</ul>`
            : ""
        }
      </section>`;
    })
    .join("");

  return `
    <section class="stats-results sltc-scorecards-page">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">MEMBER STATS</p>
          <h1>SLTC Scorecards</h1>
          <p class="member-copy">Pick an event or an older season below: teams are ranked top to bottom with their players and the matches they played. Everything here is built from the database.</p>
          ${
            isAdmin
              ? `<p class="member-copy">Site admin editing is on: edit any game's player, opponent and points, add missing games or teams, or fill missing player points/played on older seasons — every save goes straight to the database. From September onwards, use Compute this stage on a card to write that stage's points rows; archived stages stay exactly as imported.</p>`
              : ""
          }
        </div>
      </div>
      <p id="sltc-scorecard-status" class="member-note" role="status" aria-live="polite"></p>

      ${
        options.length
          ? `<div class="points-graph-competitions sltc-scorecard-select" role="group" aria-label="SLTC event or season">${options
              .map(
                (option) =>
                  `<button type="button" class="points-graph-pill${option.key === selectedKey ? " is-active" : ""}" data-scorecard-select="${escapeHtml(option.key)}">${escapeHtml(option.label)}</button>`,
              )
              .join("")}</div>${panelsHtml}`
          : `<p class="member-copy">No SLTC events or seasons are held yet.</p>`
      }
    </section>`;
}

export function connectSltcScorecardControls(supabase, onChange = () => {}) {
  const page = document.querySelector(".sltc-scorecards-page");
  if (!page) return;
  const setStatus = (message, isError = false) => {
    const status = page.querySelector("#sltc-scorecard-status");
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };
  const saveFailed = (action, error) => {
    console.error(`SLTC scorecard ${action} failed:`, error.message);
    setStatus(
      `Could not ${action}: ${error.message} (if this mentions a missing function, check migration 144 has been applied)`,
      true,
    );
  };

  page.addEventListener("click", async (event) => {
    const pill = event.target.closest("[data-scorecard-select]");
    if (pill) {
      activeScorecardKey = pill.dataset.scorecardSelect;
      page
        .querySelectorAll("[data-scorecard-select]")
        .forEach((candidate) =>
          candidate.classList.toggle("is-active", candidate === pill),
        );
      page.querySelectorAll("[data-scorecard-panel]").forEach((panel) => {
        panel.hidden = panel.dataset.scorecardPanel !== activeScorecardKey;
      });
      return;
    }
    const computeButton = event.target.closest("[data-compute-event]");
    if (computeButton) {
      const { data, error } = await supabase.rpc(
        "community_compute_sltc_event",
        { target_event_id: computeButton.dataset.computeEvent },
      );
      if (error) {
        saveFailed("compute stage", error);
        return;
      }
      setStatus(
        `Stage computed — ${Number(data || 0)} player rows written for points. Archived stages are untouched.`,
      );
      await onChange();
      return;
    }
    const inlineToggle = event.target.closest("[data-scorecard-inline-toggle]");
    if (inlineToggle) {
      const item = inlineToggle.closest("li");
      const scoreText = item?.querySelector("[data-scorecard-score-text]");
      const editor = item?.querySelector("[data-scorecard-inline-editor]");
      const input = editor?.querySelector("[data-scorecard-inline-input]");
      if (scoreText) scoreText.hidden = true;
      if (editor) editor.hidden = false;
      inlineToggle.hidden = true;
      input?.focus();
      input?.select();
      return;
    }
    const inlineCancel = event.target.closest("[data-scorecard-inline-cancel]");
    if (inlineCancel) {
      const item = inlineCancel.closest("li");
      const scoreText = item?.querySelector("[data-scorecard-score-text]");
      const editor = item?.querySelector("[data-scorecard-inline-editor]");
      const toggle = item?.querySelector("[data-scorecard-inline-toggle]");
      if (scoreText) scoreText.hidden = false;
      if (editor) editor.hidden = true;
      if (toggle) toggle.hidden = false;
      return;
    }
    const inlineSave = event.target.closest("[data-scorecard-inline-save]");
    if (inlineSave) {
      const item = inlineSave.closest("li");
      const input = item?.querySelector("[data-scorecard-inline-input]");
      let games;
      try {
        games = parseSltcGameScores(input?.value || "", 11);
      } catch (parseError) {
        setStatus(parseError.message, true);
        return;
      }
      const entrySelect = item?.querySelector("[data-scorecard-inline-entry]");
      const opponentEntrySelect = item?.querySelector(
        "[data-scorecard-inline-opponent-entry]",
      );
      const { error } = await supabase.rpc(
        "community_update_sltc_match_score",
        {
          target_match_score_id: Number(inlineSave.dataset.scorecardInlineSave),
          new_player_name:
            item?.querySelector("[data-scorecard-inline-player-name]")?.value ||
            inlineSave.dataset.playerName ||
            "",
          new_opponent_name:
            item?.querySelector("[data-scorecard-inline-opponent-name]")?.value ||
            inlineSave.dataset.opponentName ||
            "",
          new_score_points: 0,
          new_player_won: null,
          new_games: games,
          new_entry_id: entrySelect?.value || null,
          new_opponent_entry_id: opponentEntrySelect?.value || null,
        },
      );
      if (error) {
        saveFailed("save score", error);
        return;
      }
      setStatus("Score saved.");
      await onChange();
      return;
    }
    const removeButton = event.target.closest("[data-scorecard-remove]");
    if (removeButton) {
      if (!confirm("Remove this game from the scorecard?")) return;
      const { error } = await supabase.rpc(
        "community_remove_sltc_match_score",
        {
          target_match_score_id: Number(removeButton.dataset.scorecardRemove),
        },
      );
      if (error) {
        saveFailed("remove game", error);
        return;
      }
      setStatus("Game removed.");
      await onChange();
    }
  });

  page.addEventListener("submit", async (event) => {
    const form = event.target;

    const addForm = form.closest?.("[data-scorecard-add-form]");
    if (addForm) {
      event.preventDefault();
      const data = new FormData(addForm);
      let gameScores;
      try {
        gameScores = parseSltcGameScores(
          String(data.get("game_scores") || ""),
          11,
        );
      } catch (parseError) {
        setStatus(parseError.message, true);
        return;
      }
      const { error } = await supabase.rpc(
        "community_record_sltc_match",
        {
          target_event_id: addForm.dataset.eventId,
          target_entry_id: addForm.dataset.entryId,
          player_user_id: null,
          player_name: String(data.get("player_name") || ""),
          opponent_user_id: null,
          opponent_name: String(data.get("opponent_name") || ""),
          opponent_entry_id: null,
          game_scores: gameScores,
        },
      );
      if (error) {
        saveFailed("add match", error);
        return;
      }
      setStatus("Match added.");
      await onChange();
      return;
    }

    const addTeamForm = form.closest?.("[data-scorecard-add-team-form]");
    if (addTeamForm) {
      event.preventDefault();
      const data = new FormData(addTeamForm);
      const { error } = await supabase.rpc(
        "community_admin_create_sltc_entry",
        {
          target_event_id: addTeamForm.dataset.eventId,
          entry_team_name: String(data.get("team_name") || "").trim() || null,
          entry_group_id: String(data.get("group_id") || "") || null,
        },
      );
      if (error) {
        saveFailed("add team", error);
        return;
      }
      setStatus("Team entry added.");
      await onChange();
      return;
    }

    const playerStatForm = form.closest?.(
      "[data-scorecard-player-stat-form]",
    );
    if (playerStatForm) {
      event.preventDefault();
      const data = new FormData(playerStatForm);
      const playedRaw = String(data.get("played") ?? "").trim();
      const wonRaw = String(data.get("won") ?? "").trim();
      const { error } = await supabase.rpc(
        "community_admin_set_sltc_entry_player_stat",
        {
          target_entry_id: playerStatForm.dataset.entryId,
          player_display_name: String(data.get("player_name") || ""),
          player_points: Number(data.get("points")),
          player_played: playedRaw === "" ? null : Number(playedRaw),
          player_matches_won: wonRaw === "" ? null : Number(wonRaw),
        },
      );
      if (error) {
        saveFailed("save player totals", error);
        return;
      }
      setStatus("Player totals saved.");
      await onChange();
      return;
    }

    const seasonPlayerForm = form.closest?.(
      "[data-scorecard-season-player-form]",
    );
    if (seasonPlayerForm) {
      event.preventDefault();
      const data = new FormData(seasonPlayerForm);
      const pointsRaw = String(data.get("points") ?? "").trim();
      const playedRaw = String(data.get("played") ?? "").trim();
      const wonRaw = String(data.get("won") ?? "").trim();
      const { error } = await supabase.rpc(
        "community_admin_upsert_sltc_season_player",
        {
          target_season: seasonPlayerForm.dataset.season,
          target_team_name: seasonPlayerForm.dataset.teamName,
          player_display_name: String(data.get("player_name") || ""),
          player_points: pointsRaw === "" ? null : Number(pointsRaw),
          player_played: playedRaw === "" ? null : Number(playedRaw),
          player_matches_won: wonRaw === "" ? null : Number(wonRaw),
        },
      );
      if (error) {
        saveFailed("save player", error);
        return;
      }
      setStatus("Player saved.");
      await onChange();
    }
  });
}

function loadSltcEntrySelections() {
  try {
    return JSON.parse(localStorage.getItem("sltc-entry-selections") || "{}") || {};
  } catch {
    return {};
  }
}

function saveSltcEntrySelections(patch) {
  try {
    localStorage.setItem(
      "sltc-entry-selections",
      JSON.stringify({ ...loadSltcEntrySelections(), ...patch }),
    );
  } catch {}
}

export async function renderSltcEnterResultsPage(
  supabase,
  profile,
  embeddedEventId = null,
) {
  let events = [];
  let scorecards = [];
  const [eventsResult, scorecardsResult] = await Promise.all([
    supabase
      .rpc("community_list_sltc_events")
      .then((result) => result, () => ({ data: null, error: true })),
    supabase
      .rpc("community_sltc_scorecards")
      .then((result) => result, () => ({ data: null, error: true })),
  ]);
  if (!eventsResult.error) events = eventsResult.data || [];
  if (!scorecardsResult.error) scorecards = scorecardsResult.data || [];

  const teamsByEvent = {};
  for (const card of scorecards) {
    teamsByEvent[card.event_id] = (card.teams || []).map((team) => ({
      entry_id: team.entry_id,
      team_name: team.team_name,
      group_id: team.group_id,
      players: [],
    }));
  }
  await Promise.all(
    scorecards.map(async (card) => {
      try {
        const { data, error } = await supabase.rpc(
          "community_sltc_event_players",
          { target_event_id: card.event_id },
        );
        if (error) return;
        for (const player of data || []) {
          if (!player.user_id) continue;
          const team = (teamsByEvent[card.event_id] || []).find(
            (candidate) => candidate.entry_id === player.entry_id,
          );
          if (team) {
            team.players.push({
              user_id: player.user_id,
              name: player.display_name || "Member",
            });
          }
        }
      } catch {}
    }),
  );

  const saved = loadSltcEntrySelections();
  const now = Date.now();
  const openEvent = events.find(
    (event) =>
      now >= new Date(event.starts_at).getTime() &&
      (!event.scores_close_at ||
        now <= new Date(event.scores_close_at).getTime()) &&
      !event.scores_closed,
  );
  const upcomingEvent = events.find(
    (event) => new Date(event.starts_at).getTime() > now,
  );
  const defaultEventId =
    embeddedEventId &&
    events.some((event) => event.event_id === embeddedEventId)
      ? embeddedEventId
      : events.some((event) => event.event_id === saved.stageId)
        ? saved.stageId
        : openEvent?.event_id ||
          upcomingEvent?.event_id ||
          events[0]?.event_id ||
          "";
  const defaultTeams = teamsByEvent[defaultEventId] || [];
  const defaultP1Entry =
    defaultTeams.find((team) => team.entry_id === saved.p1EntryId)?.entry_id ||
    defaultTeams[0]?.entry_id ||
    "";
  const defaultP2Entry =
    defaultTeams.find((team) => team.entry_id === saved.p2EntryId)?.entry_id ||
    defaultTeams.find((team) => team.entry_id !== defaultP1Entry)?.entry_id ||
    "";
  const teamPlayers = (entryId) =>
    defaultTeams.find((team) => team.entry_id === entryId)?.players || [];
  const defaultP1User = teamPlayers(defaultP1Entry).some(
    (player) => player.user_id === saved.p1UserId,
  )
    ? saved.p1UserId
    : "";
  const defaultP2User = teamPlayers(defaultP2Entry).some(
    (player) => player.user_id === saved.p2UserId,
  )
    ? saved.p2UserId
    : "";

  const teamSelectOptions = (selectedEntryId) =>
    `<option value="">Choose a team…</option>` +
    defaultTeams
      .map(
        (team) =>
          `<option value="${escapeHtml(team.entry_id)}"${team.entry_id === selectedEntryId ? " selected" : ""}>${escapeHtml(team.team_name || "Team")}</option>`,
      )
      .join("");

  const defaultP1TeamName =
    defaultTeams.find((team) => team.entry_id === defaultP1Entry)?.team_name ||
    "";
  const defaultP2TeamName =
    defaultTeams.find((team) => team.entry_id === defaultP2Entry)?.team_name ||
    "";
  const playerOptions = (entryId, selectedUserId) =>
    `<option value="">Choose a player…</option>` +
    teamPlayers(entryId)
      .map(
        (player) =>
          `<option value="${escapeHtml(player.user_id)}"${player.user_id === selectedUserId ? " selected" : ""}>${escapeHtml(player.name)}</option>`,
      )
      .join("");

  const isAdmin = profile?.role === "admin";
  let adminGroups = [];
  if (isAdmin) {
    try {
      const { data, error } = await supabase.rpc("community_list_groups");
      if (!error) adminGroups = data || [];
    } catch {}
  }

  const entryData = {
    events: events.map((event) => ({ event_id: event.event_id })),
    teamsByEvent,
    adminGroups: adminGroups.map((group) => ({
      group_id: group.group_id,
      name: group.name,
    })),
  };

  return `
    <section class="stats-results sltc-enter-results-page">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">MEMBER STATS</p>
          <h1>Enter SLTC Results</h1>
          <p class="member-copy">On the night: pick the stage, both players and their teams, type each game's score in the middle boxes (the cursor moves on by itself), then Submit. The match goes straight onto that stage's scorecard. Dropdowns sit above text boxes — pick from a dropdown to fill its box, or just type team/player names instead; whatever you choose or type stays in the fields for the next match.</p>
        </div>
      </div>
      <p id="sltc-entry-status" class="member-note" role="status" aria-live="polite"></p>
      <form id="sltc-entry-form">
        <div class="sltc-entry-stage-row">
          <label><span>SLTC stage</span>
            <select name="stage" id="sltc-entry-stage">
              ${events
                .map(
                  (event) =>
                    `<option value="${escapeHtml(event.event_id)}"${event.event_id === defaultEventId ? " selected" : ""}>${escapeHtml(scorecardDateLabel(event.starts_at))}${event.season ? ` (${escapeHtml(event.season)})` : ""}</option>`,
                )
                .join("")}
            </select></label>
        </div>
        ${
          events.length
            ? `
        <p id="sltc-entry-no-teams" class="member-note"${defaultTeams.length ? " hidden" : ""}>No teams are entered for this stage yet. Player 1's team must be entered before a match can be recorded against it — add entries from a group's SLTC tab, the Admin SLTC panel, or the scorecard page${isAdmin ? ", or simply type the team name in Player 1's box and submit: as admin, the entry is created for you" : ""}.</p>
        <div class="sltc-entry-grid">
          <div class="sltc-entry-side">
            <h2>Player 1</h2>
            <label><span>Team</span><select name="p1_team_select" id="sltc-p1-team-select">${teamSelectOptions(defaultP1Entry)}</select></label>
            <label><span>Team name</span><input name="p1_team" id="sltc-p1-team" type="text" autocomplete="off" value="${escapeHtml(saved.p1TeamText || defaultP1TeamName)}" placeholder="…or type the team name" /></label>
            ${isAdmin ? `<button type="button" id="sltc-add-typed-team" class="button button-outline">Add typed team entry</button>` : ""}
            <label><span>Player</span><select name="p1_player" id="sltc-p1-player">${playerOptions(defaultP1Entry, defaultP1User)}</select></label>
            <label><span>Player name</span><input name="p1_name" id="sltc-p1-name" type="text" maxlength="120" value="${escapeHtml(saved.p1Name || "")}" placeholder="…or type the name" /></label>
          </div>
          <div class="sltc-entry-scores">
            <h2>Scores</h2>
            ${[0, 1, 2]
              .map(
                (gameIndex) => `
            <div class="sltc-entry-score-row">
              <span>Game ${gameIndex + 1}</span>
              <input name="score_${gameIndex * 2 + 1}" class="sltc-score-box" type="text" inputmode="numeric" autocomplete="off" aria-label="Game ${gameIndex + 1} player 1 score" />
              <span aria-hidden="true">–</span>
              <input name="score_${gameIndex * 2 + 2}" class="sltc-score-box" type="text" inputmode="numeric" autocomplete="off" aria-label="Game ${gameIndex + 1} player 2 score" />
            </div>`,
              )
              .join("")}
            <button type="submit" class="button button-primary">Submit match</button>
            <p class="member-note">Type a score and the cursor moves to the next box. Leave later games blank for a 2–0 win.</p>
          </div>
          <div class="sltc-entry-side">
            <h2>Player 2</h2>
            <label><span>Team</span><select name="p2_team_select" id="sltc-p2-team-select">${teamSelectOptions(defaultP2Entry)}</select></label>
            <label><span>Team name</span><input name="p2_team" id="sltc-p2-team" type="text" autocomplete="off" value="${escapeHtml(saved.p2TeamText || defaultP2TeamName)}" placeholder="…or type the team name" /></label>
            <label><span>Player</span><select name="p2_player" id="sltc-p2-player">${playerOptions(defaultP2Entry, defaultP2User)}</select></label>
            <label><span>Player name</span><input name="p2_name" id="sltc-p2-name" type="text" maxlength="120" value="${escapeHtml(saved.p2Name || "")}" placeholder="…or type the name" /></label>
          </div>
        </div>`
            : `<p class="member-copy">No SLTC stages are scheduled yet.</p>`
        }
      </form>
      <script type="application/json" id="sltc-entry-data">${JSON.stringify(entryData).replace(/</g, "\\u003c")}</script>
    </section>`;
}

export function connectSltcEnterResultsControls(supabase) {
  const page = document.querySelector(".sltc-enter-results-page");
  const form = document.querySelector("#sltc-entry-form");
  if (!page || !form) return;

  let entryData = { teamsByEvent: {} };
  try {
    entryData =
      JSON.parse(document.querySelector("#sltc-entry-data")?.textContent || "{}") ||
      entryData;
  } catch {}

  const stageSelect = form.querySelector("#sltc-entry-stage");
  const p1TeamSelect = form.querySelector("#sltc-p1-team-select");
  const p1Team = form.querySelector("#sltc-p1-team");
  const p1Player = form.querySelector("#sltc-p1-player");
  const p1Name = form.querySelector("#sltc-p1-name");
  const p2TeamSelect = form.querySelector("#sltc-p2-team-select");
  const p2Team = form.querySelector("#sltc-p2-team");
  const p2Player = form.querySelector("#sltc-p2-player");
  const p2Name = form.querySelector("#sltc-p2-name");
  const noTeamsNote = page.querySelector("#sltc-entry-no-teams");
  const addTypedTeamBtn = form.querySelector("#sltc-add-typed-team");
  const scoreBoxes = [...form.querySelectorAll(".sltc-score-box")];
  const status = page.querySelector("#sltc-entry-status");
  const setStatus = (message, isError = false) => {
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };

  const teamsForStage = () =>
    entryData.teamsByEvent?.[stageSelect?.value || ""] || [];
  const resolveTeam = (input) => {
    const text = (input?.value || "").trim().toLowerCase();
    if (!text) return null;
    return (
      teamsForStage().find(
        (team) => (team.team_name || "").trim().toLowerCase() === text,
      ) || null
    );
  };
  const canonicalTeamName = (text) => {
    const skeleton = (value) =>
      (value || "").toLowerCase().replace(/[^a-z]/g, "").replace(/[aeiou]/g, "");
    const wanted = skeleton(text);
    if (!wanted) return text;
    for (const teams of Object.values(entryData.teamsByEvent || {})) {
      for (const team of teams || []) {
        if (skeleton(team.team_name) === wanted) return team.team_name;
      }
    }
    return text;
  };
  const fillTeamSelect = (select, preferredEntryId = "", excludeEntryId = "") => {
    const teams = teamsForStage();
    select.innerHTML =
      `<option value="">Choose a team…</option>` +
      teams
        .map(
          (team) =>
            `<option value="${escapeHtml(team.entry_id)}">${escapeHtml(team.team_name || "Team")}</option>`,
        )
        .join("");
    const wanted =
      teams.find((team) => team.entry_id === preferredEntryId)?.entry_id ||
      teams.find((team) => team.entry_id !== excludeEntryId)?.entry_id ||
      "";
    select.value = wanted;
    return wanted;
  };
  const resolvePlayer = (teamObj, playerSelect, nameInput) => {
    const text = nameInput.value.trim();
    if (text) {
      const match = (teamObj?.players || []).find(
        (player) => player.name.trim().toLowerCase() === text.toLowerCase(),
      );
      return match
        ? { user_id: match.user_id, name: null }
        : { user_id: null, name: text };
    }
    return { user_id: playerSelect.value || null, name: null };
  };
  const fillPlayerSelect = (entryId, playerSelect, preferredUserId = "") => {
    const team = teamsForStage().find(
      (candidate) => candidate.entry_id === entryId,
    );
    playerSelect.innerHTML =
      `<option value="">Choose a player…</option>` +
      (team?.players || [])
        .map(
          (player) =>
            `<option value="${escapeHtml(player.user_id)}">${escapeHtml(player.name)}</option>`,
        )
        .join("");
    if (
      preferredUserId &&
      (team?.players || []).some(
        (player) => player.user_id === preferredUserId,
      )
    ) {
      playerSelect.value = preferredUserId;
    }
  };
  const persist = () => {
    saveSltcEntrySelections({
      stageId: stageSelect?.value || "",
      p1EntryId: resolveTeam(p1Team)?.entry_id || "",
      p2EntryId: resolveTeam(p2Team)?.entry_id || "",
      p1TeamText: p1Team?.value || "",
      p2TeamText: p2Team?.value || "",
      p1UserId: p1Player?.value || "",
      p2UserId: p2Player?.value || "",
      p1Name: p1Name?.value || "",
      p2Name: p2Name?.value || "",
    });
  };
  const updateNoTeamsNote = () => {
    if (noTeamsNote) noTeamsNote.hidden = teamsForStage().length > 0;
  };
  const refreshStageTeams = async (stageId) => {
    const { data, error } = await supabase.rpc("community_sltc_scorecards");
    if (error) throw error;
    const card = (data || []).find((candidate) => candidate.event_id === stageId);
    const teams = (card?.teams || []).map((team) => ({
      entry_id: team.entry_id,
      team_name: team.team_name,
      group_id: team.group_id,
      players: [],
    }));
    const { data: players, error: playersError } = await supabase.rpc(
      "community_sltc_event_players",
      { target_event_id: stageId },
    );
    if (!playersError) {
      for (const player of players || []) {
        if (!player.user_id) continue;
        const team = teams.find(
          (candidate) => candidate.entry_id === player.entry_id,
        );
        if (team) {
          team.players.push({
            user_id: player.user_id,
            name: player.display_name || "Member",
          });
        }
      }
    }
    if (!entryData.teamsByEvent) entryData.teamsByEvent = {};
    entryData.teamsByEvent[stageId] = teams;
  };

  const settleSide = (
    teamSelect,
    teamInput,
    playerSelect,
    nameInput,
    savedEntryId,
    savedUserId,
  ) => {
    const team = resolveTeam(teamInput);
    if (teamSelect) teamSelect.value = team?.entry_id || "";
    fillPlayerSelect(
      team?.entry_id || "",
      playerSelect,
      team && team.entry_id === savedEntryId ? savedUserId : "",
    );
    if (!nameInput.value.trim() && playerSelect.value) {
      nameInput.value =
        playerSelect.options[playerSelect.selectedIndex]?.text || "";
    }
    return team;
  };

  const initialSaved = loadSltcEntrySelections();
  settleSide(
    p1TeamSelect,
    p1Team,
    p1Player,
    p1Name,
    initialSaved.p1EntryId,
    initialSaved.p1UserId,
  );
  settleSide(
    p2TeamSelect,
    p2Team,
    p2Player,
    p2Name,
    initialSaved.p2EntryId,
    initialSaved.p2UserId,
  );
  updateNoTeamsNote();

  stageSelect?.addEventListener("change", () => {
    const saved = loadSltcEntrySelections();
    const teams = teamsForStage();
    const p1EntryId = fillTeamSelect(p1TeamSelect, saved.p1EntryId);
    const p1TeamObj =
      teams.find((team) => team.entry_id === p1EntryId) || null;
    if (p1Team) p1Team.value = p1TeamObj?.team_name || "";
    fillPlayerSelect(
      p1EntryId,
      p1Player,
      p1TeamObj && p1TeamObj.entry_id === saved.p1EntryId
        ? saved.p1UserId
        : "",
    );
    if (p1Player.value && p1Name) {
      p1Name.value =
        p1Player.options[p1Player.selectedIndex]?.text || p1Name.value;
    }
    const p2EntryId = fillTeamSelect(
      p2TeamSelect,
      saved.p2EntryId,
      p1EntryId,
    );
    const p2TeamObj =
      teams.find((team) => team.entry_id === p2EntryId) || null;
    if (p2Team) p2Team.value = p2TeamObj?.team_name || "";
    fillPlayerSelect(
      p2EntryId,
      p2Player,
      p2TeamObj && p2TeamObj.entry_id === saved.p2EntryId
        ? saved.p2UserId
        : "",
    );
    if (p2Player.value && p2Name) {
      p2Name.value =
        p2Player.options[p2Player.selectedIndex]?.text || p2Name.value;
    }
    persist();
    updateNoTeamsNote();
    scoreBoxes[0]?.focus();
  });
  const syncFromTeamSelect = (
    teamSelect,
    teamInput,
    playerSelect,
    nameInput,
    savedEntryKey,
    savedUserKey,
  ) => () => {
    const team =
      teamsForStage().find(
        (candidate) => candidate.entry_id === teamSelect.value,
      ) || null;
    if (teamInput) teamInput.value = team?.team_name || "";
    const saved = loadSltcEntrySelections();
    fillPlayerSelect(
      team?.entry_id || "",
      playerSelect,
      team && team.entry_id === saved[savedEntryKey] ? saved[savedUserKey] : "",
    );
    if (playerSelect.value && nameInput) {
      nameInput.value =
        playerSelect.options[playerSelect.selectedIndex]?.text || "";
    }
    persist();
    playerSelect?.focus();
  };
  const syncFromTeamText = (
    teamSelect,
    teamInput,
    playerSelect,
    savedEntryKey,
    savedUserKey,
  ) => () => {
    const team = resolveTeam(teamInput);
    if (teamSelect) teamSelect.value = team?.entry_id || "";
    const saved = loadSltcEntrySelections();
    fillPlayerSelect(
      team?.entry_id || "",
      playerSelect,
      team && team.entry_id === saved[savedEntryKey] ? saved[savedUserKey] : "",
    );
    persist();
  };
  p1TeamSelect?.addEventListener(
    "change",
    syncFromTeamSelect(p1TeamSelect, p1Team, p1Player, p1Name, "p1EntryId", "p1UserId"),
  );
  p2TeamSelect?.addEventListener(
    "change",
    syncFromTeamSelect(p2TeamSelect, p2Team, p2Player, p2Name, "p2EntryId", "p2UserId"),
  );
  p1Team?.addEventListener(
    "change",
    syncFromTeamText(p1TeamSelect, p1Team, p1Player, "p1EntryId", "p1UserId"),
  );
  p2Team?.addEventListener(
    "change",
    syncFromTeamText(p2TeamSelect, p2Team, p2Player, "p2EntryId", "p2UserId"),
  );
  const onPlayerSelectChange = (playerSelect, nameInput) => () => {
    if (playerSelect.value && nameInput) {
      nameInput.value =
        playerSelect.options[playerSelect.selectedIndex]?.text || "";
    }
    persist();
  };
  p1Player?.addEventListener(
    "change",
    onPlayerSelectChange(p1Player, p1Name),
  );
  p2Player?.addEventListener(
    "change",
    onPlayerSelectChange(p2Player, p2Name),
  );
  p1Name?.addEventListener("change", persist);
  p2Name?.addEventListener("change", persist);
  p1Name?.addEventListener("input", persist);
  p2Name?.addEventListener("input", persist);

  addTypedTeamBtn?.addEventListener("click", async () => {
    const text = p1Team.value.trim();
    if (!text) {
      setStatus("Type the team name first, then add its entry.", true);
      return;
    }
    if (resolveTeam(p1Team)) {
      setStatus(`"${text}" is already entered for this stage.`, false);
      return;
    }
    const group = (entryData.adminGroups || []).find(
      (candidate) =>
        (candidate.name || "").trim().toLowerCase() === text.toLowerCase(),
    );
    const { error } = await supabase.rpc(
      "community_admin_create_sltc_entry",
      {
        target_event_id: stageSelect.value,
        entry_team_name: group ? null : canonicalTeamName(text),
        entry_group_id: group?.group_id || null,
      },
    );
    if (error) {
      setStatus(
        `Could not add team entry: ${error.message} (check migration 118 has been applied)`,
        true,
      );
      return;
    }
    try {
      await refreshStageTeams(stageSelect.value);
    } catch {}
    const team = resolveTeam(p1Team);
    if (p1TeamSelect) p1TeamSelect.value = team?.entry_id || "";
    fillPlayerSelect(team?.entry_id || "", p1Player, p1Player.value || "");
    updateNoTeamsNote();
    persist();
    setStatus(`Team entry added for ${text} — now submit the match.`);
  });

  scoreBoxes.forEach((box, index) => {
    box.addEventListener("input", () => {
      box.value = box.value.replace(/\D/g, "").slice(0, 2);
      clearTimeout(box._sltcAdvanceTimer);
      if (box.value.length === 2) {
        scoreBoxes[index + 1]?.focus();
        scoreBoxes[index + 1]?.select();
      } else if (box.value.length === 1) {
        box._sltcAdvanceTimer = setTimeout(() => {
          if (document.activeElement === box && box.value.length === 1) {
            scoreBoxes[index + 1]?.focus();
            scoreBoxes[index + 1]?.select();
          }
        }, box.value === "1" ? 850 : 450);
      }
    });
    box.addEventListener("keydown", (event) => {
      if (event.key === "Backspace" && !box.value) {
        event.preventDefault();
        scoreBoxes[index - 1]?.focus();
        scoreBoxes[index - 1]?.select();
      }
      if (event.key === "Enter") {
        event.preventDefault();
        form.requestSubmit();
      }
    });
  });

  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const games = [];
    for (let gameIndex = 0; gameIndex < 3; gameIndex += 1) {
      const first = scoreBoxes[gameIndex * 2]?.value.trim() || "";
      const second = scoreBoxes[gameIndex * 2 + 1]?.value.trim() || "";
      if (!first && !second) {
        if (
          scoreBoxes
            .slice(gameIndex * 2)
            .some((box) => box.value.trim() !== "")
        ) {
          setStatus(`Enter the game ${gameIndex + 1} score first.`, true);
          return;
        }
        break;
      }
      if (!first || !second) {
        setStatus(
          `Game ${gameIndex + 1} needs both scores (player 1 and player 2).`,
          true,
        );
        return;
      }
      games.push({ player: Number(first), opponent: Number(second) });
    }
    if (!games.length) {
      setStatus("Enter at least one game score, like 11-9.", true);
      return;
    }

    let p1EntryTeam = resolveTeam(p1Team);
    let p2EntryTeam = resolveTeam(p2Team);
    // Admins: a typed-but-not-entered team name creates its entry
    // for this stage on submit, so the match can attach to it.
    if (
      addTypedTeamBtn &&
      (!p1EntryTeam || (p2Team.value.trim() && !p2EntryTeam))
    ) {
      for (const [teamInput, resolved] of [
        [p1Team, p1EntryTeam],
        [p2Team, p2EntryTeam],
      ]) {
        const text = teamInput.value.trim();
        if (!text || resolved) continue;
        const group = (entryData.adminGroups || []).find(
          (candidate) =>
            (candidate.name || "").trim().toLowerCase() ===
            text.toLowerCase(),
        );
        const { error: createError } = await supabase.rpc(
          "community_admin_create_sltc_entry",
          {
            target_event_id: stageSelect.value,
            entry_team_name: group ? null : canonicalTeamName(text),
            entry_group_id: group?.group_id || null,
          },
        );
        if (createError) {
          setStatus(
            `Could not add team entry for "${text}": ${createError.message}`,
            true,
          );
          return;
        }
      }
      try {
        await refreshStageTeams(stageSelect.value);
      } catch {}
      p1EntryTeam = resolveTeam(p1Team);
      p2EntryTeam = resolveTeam(p2Team);
      if (p1TeamSelect) p1TeamSelect.value = p1EntryTeam?.entry_id || "";
      if (p2TeamSelect) p2TeamSelect.value = p2EntryTeam?.entry_id || "";
      fillPlayerSelect(p1EntryTeam?.entry_id || "", p1Player, p1Player.value || "");
      fillPlayerSelect(p2EntryTeam?.entry_id || "", p2Player, p2Player.value || "");
      updateNoTeamsNote();
      persist();
    }
    if (!p1EntryTeam) {
      setStatus(
        `Player 1's team isn't entered for this stage yet. Pick an entered team above, or type its exact name${addTypedTeamBtn ? " — submitting as admin will create the entry for you" : " (a group admin needs to enter the squad for this stage first)"}.`,
        true,
      );
      return;
    }
    const p1Resolved = resolvePlayer(p1EntryTeam, p1Player, p1Name);
    const p2Resolved = resolvePlayer(p2EntryTeam, p2Player, p2Name);
    if (!p1Resolved.user_id && !p1Resolved.name) {
      setStatus("Choose player 1, or type their name.", true);
      return;
    }
    if (!p2Resolved.user_id && !p2Resolved.name) {
      setStatus("Choose player 2, or type their name.", true);
      return;
    }

    persist();
    const submitButton = form.querySelector('button[type="submit"]');
    if (submitButton) submitButton.disabled = true;
    const { error } = await supabase.rpc("community_record_sltc_match", {
      target_event_id: stageSelect.value,
      target_entry_id: p1EntryTeam.entry_id,
      player_user_id: p1Resolved.user_id,
      player_name: p1Resolved.name,
      opponent_user_id: p2Resolved.user_id,
      opponent_name: p2Resolved.name,
      opponent_entry_id: p2EntryTeam?.entry_id || null,
      game_scores: games,
    });
    if (submitButton) submitButton.disabled = false;
    if (error) {
      console.error("SLTC match entry failed:", error.message);
      setStatus(
        `Could not record match: ${error.message} (if this mentions a missing function, check migration 132 has been applied)`,
        true,
      );
      return;
    }
    const gamesWon = games.filter((game) => game.player > game.opponent).length;
    setStatus(
      `Match recorded — ${formatSltcGameScores(games)} (${gamesWon} game${gamesWon === 1 ? "" : "s"} to player 1). Stage, teams and players are left selected for the next match.`,
    );
    scoreBoxes.forEach((box) => {
      box.value = "";
    });
    scoreBoxes[0]?.focus();
  });
}

async function renderSltcExportQueuePage(supabase, profile) {
  const isAdmin = profile?.role === "admin";
  const { data, error } = await supabase.rpc(
    "community_sltc_export_queue_list",
  );

  if (error) {
    return `
    <section class="stats-results sltc-export-queue-page">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">MEMBER STATS</p>
          <h1>SquashLevels export queue</h1>
        </div>
      </div>
      <div class="member-panel">
        <p class="member-error">The export queue could not be loaded: ${escapeHtml(error.message)}. Check that migration 171 has been applied.</p>
      </div>
    </section>`;
  }

  const { data: pausedData } = await supabase.rpc(
    "community_sltc_export_paused",
  );
  const exportPaused = pausedData === true;
  const rows = data || [];
  const privacySuffix = (privacy) =>
    privacy ? ` <span class="group-chip">Private</span>` : "";

  return `
    <section class="stats-results sltc-export-queue-page">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">MEMBER STATS</p>
          <h1>SquashLevels export queue</h1>
          <p class="member-copy">Canonical SLTC results from September 2026 onwards waiting to be exported to SquashLevels, exactly as they will be sent — each fixture once. Check them against the scorecards before go-live.</p>
        </div>
      </div>
      <p id="sltc-export-status" class="member-note" role="status" aria-live="polite"></p>
      ${
        exportPaused
          ? `<p class="member-error">Export to SquashLevels paused by an admin — results keep being added to the queue but will not be sent until it is resumed.</p>`
          : ""
      }
      ${
        rows.length
          ? `
      ${
        isAdmin
          ? `<p><button type="button" class="button button-outline" id="sltc-export-pause-toggle" data-paused="${exportPaused}">${exportPaused ? "Resume export" : "Pause export"}</button> <button type="button" class="button button-primary" id="sltc-export-mark-all">Mark all shown as exported</button></p>`
          : ""
      }
      <div class="table-wrap">
        <table class="member-table">
          <thead><tr>
            <th scope="col">Date</th>
            <th scope="col">Fixture</th>
            <th scope="col">Group</th>
            <th scope="col">Player 1</th>
            <th scope="col">Player 2</th>
            <th scope="col">Results</th>
            <th scope="col">Matchtype</th>
          </tr></thead>
          <tbody>
            ${rows
              .map(
                (row) => `
              <tr>
                <td>${escapeHtml(row.match_date)}<br />${escapeHtml(String(row.match_time).slice(0, 5))}</td>
                <td>${escapeHtml(row.fixture_id)}</td>
                <td>${escapeHtml(row.group_name || "—")}</td>
                <td>${escapeHtml(row.player1_name)}${row.club1 ? `<br /><small>${escapeHtml(row.club1)}</small>` : ""}${privacySuffix(row.player1_privacy)}</td>
                <td>${escapeHtml(row.player2_name)}${row.club2 ? `<br /><small>${escapeHtml(row.club2)}</small>` : ""}${privacySuffix(row.player2_privacy)}</td>
                <td>${escapeHtml(row.results)}</td>
                <td>${escapeHtml(row.matchtype)}</td>
              </tr>`,
              )
              .join("")}
          </tbody>
        </table>
      </div>
      <script type="application/json" id="sltc-export-data">${JSON.stringify({ fixtureIds: rows.map((row) => row.fixture_id) }).replace(/</g, "\\u003c")}</script>`
          : `<div class="member-panel"><p class="member-copy">No results are waiting to be exported.${isAdmin ? "" : " (Results appear here for group admins and captains of the group they were played for.)"}</p></div>`
      }
    </section>`;
}

export function connectSltcExportQueueControls(supabase, onChange = () => {}) {
  const page = document.querySelector(".sltc-export-queue-page");
  const markButton = document.querySelector("#sltc-export-mark-all");
  if (!page) return;
  const status = page.querySelector("#sltc-export-status");
  const setStatus = (message, isError = false) => {
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };
  const pauseButton = document.querySelector("#sltc-export-pause-toggle");
  pauseButton?.addEventListener("click", async () => {
    const pausing = pauseButton.dataset.paused !== "true";
    if (
      !confirm(
        pausing
          ? "Pause exporting to SquashLevels? Results will keep being added to the queue."
          : "Resume exporting to SquashLevels?",
      )
    ) {
      return;
    }
    pauseButton.disabled = true;
    const { error } = await supabase.rpc(
      "community_admin_set_sltc_export_paused",
      { paused: pausing },
    );
    if (error) {
      setStatus(`Could not ${pausing ? "pause" : "resume"}: ${error.message}`, true);
      pauseButton.disabled = false;
      return;
    }
    setStatus(pausing ? "Export queue paused." : "Export queue resumed.");
    await onChange();
  });
  markButton?.addEventListener("click", async () => {
    let fixtureIds = [];
    try {
      fixtureIds =
        JSON.parse(
          document.querySelector("#sltc-export-data")?.textContent || "{}",
        ).fixtureIds || [];
    } catch {}
    if (!fixtureIds.length) return;
    if (
      !confirm(
        `Mark ${fixtureIds.length} result${fixtureIds.length === 1 ? "" : "s"} as exported to SquashLevels?`,
      )
    ) {
      return;
    }
    markButton.disabled = true;
    const { data, error } = await supabase.rpc(
      "community_admin_mark_sltc_exported",
      { fixture_ids: fixtureIds },
    );
    if (error) {
      setStatus(`Could not mark as exported: ${error.message}`, true);
      markButton.disabled = false;
      return;
    }
    setStatus(`Marked ${data} result${data === 1 ? "" : "s"} as exported.`);
    await onChange();
  });
}

export async function renderStatsPage(supabase, page, profile = null) {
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
      return await renderStatsOverviewPage(supabase);
    }

    if (page.id === "leaderboard") {
      return await renderLeaderboard(supabase);
    }

    if (page.id === "points") {
      const { data: rules, error } = await supabase.rpc(
        "community_points_get_rules",
      );
      if (error || !rules) {
        console.error(
          "Community Points rules load failed:",
          error?.message || "No rules were returned.",
        );
        throw new Error(
          "Community Points rules could not be loaded. Please check that migration 035 has been applied and refresh the rules from the Admin page.",
        );
      }
      return renderCommunityPointsPage(rules);
    }
    if (page.id === "teams") {
      return await renderTeamsPage(supabase);
    }

    if (page.id === "sltc-scorecards") {
      return await renderSltcScorecardsPage(supabase, profile);
    }

    if (page.id === "sltc-enter-results") {
      return await renderSltcEnterResultsPage(supabase, profile);
    }

    if (page.id === "sltc-export-queue") {
      return await renderSltcExportQueuePage(supabase, profile);
    }

    const rows = await loadView(
      supabase,
      "member_competition_stats",
      "*",
      competitionStatsOrder,
      pageCompetitionIds[page.id]
        ? { column: "competition_id", value: pageCompetitionIds[page.id] }
        : null,
    );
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
    if (page.id === "squash-levels-team-challenge") {
      return await renderSltcPage(supabase, competitionRows, profile);
    }
    return renderCompetitionRows(
      competitionRows,
      page.id === "wednesday-handicap",
    );
  } catch (error) {
    return renderError(error.message);
  }
}

export function setActivePlayerProfile(playerKey) {
  activePlayerProfileKey = playerKey;
  showAllProfileShouts = false;
  showAllProfileActivity = false;
}

export function getActivePlayerProfileKey() {
  return activePlayerProfileKey;
}

export function setPlayerProfileShoutsExpanded(expanded) {
  showAllProfileShouts = expanded;
}

export function setPlayerProfileActivityExpanded(expanded) {
  showAllProfileActivity = expanded;
}
