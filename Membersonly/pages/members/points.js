import { escapeHtml } from "../../../shared/html.js";
import {
  competitionName,
  competitionPointsLabel,
} from "../competition-points.js";
import { mergeDuplicateTitleActivity } from "../stats/player-profile/utils.js";
import { renderMyCompetitions } from "./competitions.js";



function formatPoints(value) {
  const points = Number(value ?? 0);
  return Number.isFinite(points) ? points.toLocaleString() : "0";
}

let showAllPointsHistory = false;

function renderPointsActivity(activity, error, showAllHistory) {
  if (error) {
    return '<p class="member-error">Your progress history could not be loaded. Check that migration 106 has been applied.</p>';
  }
  const displayActivity = mergeDuplicateTitleActivity(activity);
  if (!displayActivity.length) {
    return '<p class="member-copy">Your Community Points history will appear here after an import adds points from your competition results.</p>';
  }
  return `
    <ol class="points-history-list">
      ${displayActivity.map((item) => {
        const gained = Number(item.points_gained);
        const previousLevel = item.previous_level ??
          (item.activity_type === "level_up" ? item.previous_value : null);
        const newLevel = item.new_level ??
          (item.activity_type === "level_up" ? item.new_value : null);
        const leveledUp = previousLevel !== null && newLevel !== null &&
          Number(newLevel) > Number(previousLevel);
        const climbedRank = gained > 0 &&
          item.previous_rank !== null && item.previous_rank !== undefined &&
          item.new_rank !== null && item.new_rank !== undefined &&
          Number(item.new_rank) < Number(item.previous_rank);
        const competitions = Array.isArray(item.changed_competitions)
          ? item.changed_competitions.filter((event) => Number(event.points_gained) > 0)
          : [];
        const date = new Date(item.created_at);
        const dateLabel = Number.isNaN(date.getTime())
          ? "Date unavailable"
          : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
        return `
          <li class="points-history-item${leveledUp ? " points-history-level-up" : ""}">
            <span class="points-history-mark" aria-hidden="true">${leveledUp ? "★" : climbedRank ? "↗" : "+"}</span>
            <div>
              ${leveledUp ? `<strong class="points-level-up-message">Congratulations! You are now level ${escapeHtml(newLevel)}.</strong>` : ""}
              ${gained > 0 ? `<strong>+${formatPoints(gained)} Community Points</strong>` : ""}
              ${climbedRank && gained > 0 ? `<strong>Community leaderboard climb: #${formatPoints(item.previous_rank)} → #${formatPoints(item.new_rank)}</strong>` : ""}
              ${competitions.map((event) => `
                <span class="points-history-event">
                  ${escapeHtml(competitionName(event.competition))}${event.title ? ` — ${escapeHtml(event.title)}` : ""}: +${formatPoints(event.points_gained)} ${escapeHtml(competitionPointsLabel(event.competition))}
                  ${Number.isInteger(Number(event.previous_rank)) && Number.isInteger(Number(event.new_rank)) && Number(event.new_rank) > 0 && Number(event.new_rank) < Number(event.previous_rank)
                    ? `· ${escapeHtml(event.season || "Season")} rank #${formatPoints(event.previous_rank)} → #${formatPoints(event.new_rank)}`
                    : ""}
                  ${Number.isInteger(Number(event.all_time_previous_rank)) && Number.isInteger(Number(event.all_time_new_rank)) && Number(event.all_time_new_rank) > 0 && Number(event.all_time_new_rank) < Number(event.all_time_previous_rank)
                    ? `· All-time rank #${formatPoints(event.all_time_previous_rank)} → #${formatPoints(event.all_time_new_rank)}`
                    : ""}
                </span>
              `).join("")}
              <time datetime="${escapeHtml(item.created_at)}">${escapeHtml(dateLabel)}</time>
            </div>
          </li>
        `;
      }).join("")}
    </ol>
    ${activity.length >= 5 ? `
      <button class="button button-outline points-history-toggle" type="button" data-show-all="${showAllHistory}">
        ${showAllHistory ? "Show recent progress" : "View full history"}
      </button>
    ` : ""}
  `;
}

function renderCompetitionBreakdown(competitions) {
  if (!competitions.length) {
    return `
      <div class="points-empty">
        <h3>No Community Points yet</h3>
        <p>Your Community Points by competition will appear here after results are imported for your linked player profile.</p>
      </div>
    `;
  }

  return `
    <div class="points-competition-list">
      ${competitions.map((competition) => `
        <details class="points-competition">
          <summary>
            <span>${escapeHtml(competition.competition)}</span>
            <strong>${formatPoints(competition.total_points)} Community Points</strong>
          </summary>
          <div class="table-wrap">
            <table class="member-table points-season-table">
              <thead><tr><th scope="col">${competition.competition === "Titles" ? "Title" : "Season"}</th><th scope="col">Community Points earned</th></tr></thead>
              <tbody>
                ${(competition.seasons || []).map((season) => `
                  <tr><td>${escapeHtml(season.season)}</td><td>${formatPoints(season.points)}</td></tr>
                `).join("")}
              </tbody>
              <tfoot><tr><th scope="row">Community Points from ${competition.competition === "Titles" ? "titles" : "competition"}</th><th>${formatPoints(competition.total_points)}</th></tr></tfoot>
            </table>
          </div>
        </details>
      `).join("")}
    </div>
  `;
}

function renderUnlockedPowers(powers) {
  if (!powers.length) {
    return '<p class="points-empty-copy">No level powers are currently unlocked for this account.</p>';
  }

  return `
    <ul class="points-power-list">
      ${powers.map((power) => `
        <li>
          <span class="points-power-check" aria-hidden="true">✓</span>
          <div>
            <strong>${escapeHtml(power.description)}</strong>
            <span>Unlocked at level ${escapeHtml(power.minimum_level)}</span>
          </div>
        </li>
      `).join("")}
    </ul>
  `;
}

const GRAPH_COLORS = [
  "#39a9ff",
  "#d5ff3f",
  "#ff9f43",
  "#b388ff",
  "#ff6b9d",
  "#4dd0a6",
  "#ffd54f",
  "#90caf9",
];

let graphPeers = [];
let graphCompetition = null;
let graphOwnPlayerKey = null;

function formatAxisValue(value) {
  if (Math.abs(value) >= 1000) {
    return `${(value / 1000).toFixed(value % 1000 ? 1 : 0).replace(/\.0$/, "")}k`;
  }
  return String(Math.round(value));
}

function cumulativePoints(rows) {
  const points = [];
  let cumulative = 0;
  for (const row of rows) {
    cumulative += Number(row.points_gained || 0);
    points.push({ t: new Date(row.created_at).getTime(), cum: cumulative });
  }
  return points;
}

function buildGraphSvg(seriesList) {
  const width = 640;
  const height = 300;
  const margin = { top: 14, right: 14, bottom: 30, left: 46 };
  const plotW = width - margin.left - margin.right;
  const plotH = height - margin.top - margin.bottom;
  let tMin = Infinity;
  let tMax = -Infinity;
  let yMaxRaw = 0;
  let yMinRaw = 0;
  for (const series of seriesList) {
    for (const point of series.points) {
      tMin = Math.min(tMin, point.t);
      tMax = Math.max(tMax, point.t);
      yMaxRaw = Math.max(yMaxRaw, point.cum);
      yMinRaw = Math.min(yMinRaw, point.cum);
    }
  }
  const now = Date.now();
  if (!Number.isFinite(tMin)) {
    tMin = now - 30 * 864e5;
    tMax = now;
  }
  if (tMax <= tMin) tMax = tMin + 864e5;
  const domainStart = tMin;
  const pad = (tMax - tMin) * 0.04;
  tMin -= pad;
  tMax += pad;

  const steps = [50, 100, 250, 500, 1000, 2500, 5000, 10000, 25000, 50000, 100000];
  const step = steps.find((candidate) => candidate >= yMaxRaw / 4) || 100000;
  const yMax = Math.max(step * 4, step);
  const yMin = yMinRaw < 0 ? -step * 2 : 0;

  const x = (t) => margin.left + ((t - tMin) / (tMax - tMin)) * plotW;
  const y = (value) =>
    margin.top + plotH - ((value - yMin) / (yMax - yMin)) * plotH;

  let grid = "";
  for (let value = yMin; value <= yMax; value += step) {
    grid += `
      <line class="points-graph-grid" x1="${margin.left}" x2="${width - margin.right}" y1="${y(value)}" y2="${y(value)}"></line>
      <text x="${margin.left - 6}" y="${y(value)}" dy="0.32em" text-anchor="end">${formatAxisValue(value)}</text>`;
  }
  let xLabels = "";
  for (let i = 0; i <= 4; i++) {
    const t = tMin + ((tMax - tMin) * i) / 4;
    const label = new Date(t).toLocaleDateString([], {
      month: "short",
      year: "2-digit",
    });
    xLabels += `<text x="${x(t)}" y="${height - 8}" text-anchor="middle">${escapeHtml(label)}</text>`;
  }

  const paths = seriesList
    .map((series) => {
      const points = [
        { t: domainStart, cum: 0 },
        ...series.points,
      ];
      const d = points
        .map(
          (point, index) =>
            `${index === 0 ? "M" : "L"}${x(point.t).toFixed(1)},${y(point.cum).toFixed(1)}`,
        )
        .join(" ");
      const last = points[points.length - 1];
      const total = last ? last.cum : 0;
      return `
        <title>${escapeHtml(series.name)}: ${formatPoints(total)} Community Points</title>
        <path d="${d}" fill="none" stroke="${series.color}" stroke-width="2.5" stroke-linejoin="round"></path>
        <circle cx="${x(last.t)}" cy="${y(last.cum)}" r="3.5" fill="${series.color}"></circle>`;
    })
    .join("");

  return `
    <svg viewBox="0 0 ${width} ${height}" role="img" aria-label="Points growth graph">
      ${grid}
      <line class="points-graph-axis" x1="${margin.left}" x2="${width - margin.right}" y1="${y(0)}" y2="${y(0)}"></line>
      ${xLabels}
      ${paths}
    </svg>`;
}

async function fetchGraphSeries(supabase, playerKey) {
  const { data, error } = await supabase.rpc(
    "community_points_graph_series",
    {
      target_player_keys: [playerKey],
      competition_ids: graphCompetition ? [graphCompetition] : null,
    },
  );
  if (error) throw error;
  return data || [];
}

async function refreshGraph(supabase) {
  const chartElement = document.querySelector("#points-graph-chart");
  const legendElement = document.querySelector("#points-graph-legend");
  if (!chartElement || !graphOwnPlayerKey) return;

  if (legendElement) {
    const chip = (name, color, removeKey) => `
      <span class="points-graph-chip">
        <span class="points-graph-chip-dot" style="background: ${color}" aria-hidden="true"></span>
        ${escapeHtml(name)}
        ${removeKey ? `<button type="button" data-graph-remove="${escapeHtml(removeKey)}" aria-label="Remove ${escapeHtml(name)} from graph">×</button>` : ""}
      </span>`;
    legendElement.innerHTML = [
      chip("You", GRAPH_COLORS[0], null),
      ...graphPeers.map((peer, index) =>
        chip(peer.name, GRAPH_COLORS[(index + 1) % GRAPH_COLORS.length], peer.playerKey),
      ),
    ].join("");
  }

  try {
    const [ownRows, ...peerRows] = await Promise.all([
      fetchGraphSeries(supabase, graphOwnPlayerKey),
      ...graphPeers.map((peer) => fetchGraphSeries(supabase, peer.playerKey)),
    ]);
    const seriesList = [
      {
        name: "You",
        color: GRAPH_COLORS[0],
        points: cumulativePoints(ownRows),
      },
      ...graphPeers.map((peer, index) => ({
        name: peer.name,
        color: GRAPH_COLORS[(index + 1) % GRAPH_COLORS.length],
        points: cumulativePoints(peerRows[index]),
      })),
    ];
    const hasData = seriesList.some((series) => series.points.length);
    chartElement.innerHTML = hasData
      ? buildGraphSvg(seriesList)
      : `<p class="member-note">No points events in this selection yet. Imported results will grow the graph over time.</p>`;
  } catch (error) {
    console.error("Points graph load failed:", error.message);
    chartElement.innerHTML = `<p class="member-error">Graph could not be loaded. Please check that migration 108 has been applied.</p>`;
  }
}

export async function renderMemberPoints(supabase, profile) {
  const { data: rows, error } = await supabase.rpc("community_points_summary");
  if (error) {
    console.error("Member points load failed:", error.message);
    return `
      <section class="member-page" aria-labelledby="points-title">
        <header class="member-heading">
          <div>
            <p class="member-eyebrow">YOUR PROGRESSION</p>
            <h1 id="points-title">My Squash</h1>
            <p class="member-copy">Your Community Points, competition breakdown, next level, and unlocked powers.</p>
          </div>
        </header>
        <section class="member-panel">
          <p class="member-error">Your points summary could not be loaded. Please check that the latest points database update has been applied.</p>
        </section>
      </section>
    `;
  }

  const summary = rows?.[0];
  if (!summary?.player_linked) {
    if (summary?.is_admin) {
      return `
        <section class="member-page points-page" aria-labelledby="points-title">
          <header class="member-heading">
            <div>
              <p class="member-eyebrow">YOUR PROGRESSION</p>
              <h1 id="points-title">My Squash</h1>
              <p class="member-copy">Administrator accounts automatically have every active level power.</p>
            </div>
          </header>
          <section class="member-panel points-powers-panel" aria-labelledby="points-powers-title">
            <div class="member-kicker">ADMINISTRATOR ACCESS</div>
            <h2 id="points-powers-title">All active powers</h2>
            <p class="member-copy">These are the progression powers currently marked active. Inactive or unfinished powers are not included.</p>
            ${renderUnlockedPowers(summary.unlocked_powers || [])}
          </section>
          <div class="stats-empty">
            <span class="stats-empty-mark" aria-hidden="true">01</span>
            <h2>Your player profile is not linked yet</h2>
            <p>Your administrator powers are active, but competition points and player-level progress require a linked player profile.</p>
          </div>
        </section>
      `;
    }
    return `
      <section class="member-page" aria-labelledby="points-title">
        <header class="member-heading">
          <div>
            <p class="member-eyebrow">YOUR PROGRESSION</p>
            <h1 id="points-title">My Squash</h1>
            <p class="member-copy">Your Community Points, competition breakdown, next level, and unlocked powers.</p>
          </div>
        </header>
        <div class="stats-empty">
          <span class="stats-empty-mark" aria-hidden="true">01</span>
          <h2>Your player profile is not linked yet</h2>
          <p>An administrator can link your member account to your competition player profile. Your points and level powers will appear here once it is linked.</p>
        </div>
      </section>
    `;
  }

  const totalPoints = Number(summary.total_points ?? 0);
  const pointsToNext = Number(summary.points_to_next_level ?? 0);
  const breakdown = summary.competition_breakdown || [];
  const unlockedPowers = summary.unlocked_powers || [];
  const { data: pointsActivity, error: pointsActivityError } = await supabase.rpc(
    "community_my_points_activity",
    { include_all_history: showAllPointsHistory },
  );
  if (pointsActivityError) {
    console.error("Member points activity load failed:", pointsActivityError.message);
  }
  graphOwnPlayerKey = profile?.player_key || null;
  const { data: friendsData } = await supabase.rpc("community_list_friends");
  const friendOptions = ((friendsData?.friends || []).filter(
    (friend) =>
      friend.profile_available &&
      friend.player_key &&
      friend.player_key !== graphOwnPlayerKey &&
      !graphPeers.some((peer) => peer.playerKey === friend.player_key),
  ).map(
    (friend) =>
      `<option value="${escapeHtml(friend.player_key)}">${escapeHtml(friend.friend_name)}</option>`,
  ).join(""));
  const competitionPills = [
    `<button type="button" class="points-graph-pill${graphCompetition === null ? " is-active" : ""}" data-graph-competition="">All competitions</button>`,
    ...breakdown
      .map((competition) => competition.competition_id)
      .filter(Boolean)
      .map(
        (competitionId) =>
          `<button type="button" class="points-graph-pill${graphCompetition === competitionId ? " is-active" : ""}" data-graph-competition="${escapeHtml(competitionId)}">${escapeHtml(competitionName(competitionId))}</button>`,
      ),
  ].join("");

  const competitionsHtml = await renderMyCompetitions(supabase, profile, {
    embedded: true,
  });

  const level = Number(summary.member_level) || 1;
  const currentLevelFloor =
    level <= 1 ? 0 : (level - 1) * 100 + (10 * (level - 2) * (level - 1)) / 2;
  const pointsWithinLevel = Math.max(0, totalPoints - currentLevelFloor);
  const pointsForLevel = Math.max(
    1,
    Number(summary.next_level_total_points) - currentLevelFloor,
  );
  const progressPercent = Number(summary.next_level_total_points) > 0
    ? Math.max(0, Math.min(100, (pointsWithinLevel / pointsForLevel) * 100))
    : 100;

  return `
    <section class="member-page points-page" aria-labelledby="points-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">YOUR PROGRESSION</p>
          <h1 id="points-title">My Squash</h1>
          <p class="member-copy">A breakdown of your Community Points, level progress, and powers already unlocked.</p>
          <nav class="points-anchor-nav" aria-label="My Squash sections">
            <a class="points-graph-pill" href="#points-graph-title">Graph</a>
            <a class="points-graph-pill" href="#points-breakdown-title">Breakdown</a>
            <a class="points-graph-pill" href="#points-history-title">History</a>
            <a class="points-graph-pill" href="#points-powers-title">Powers</a>
            <a class="points-graph-pill" href="#my-competitions-anchor-title">Competitions</a>
          </nav>
        </div>
      </header>

      <section class="member-panel points-graph-panel" aria-labelledby="points-graph-title">
        <div class="member-kicker">COMPARE AND GROW</div>
        <h2 id="points-graph-title">Points growth graph</h2>
        <p class="member-copy">How your Community Points have grown over time. Add friends to compare lines, and pick a competition to see just those points.</p>
        <div class="points-graph-controls">
          <label><span>Add a friend</span>
            <select id="points-graph-friend-select">${friendOptions || `<option value="">No friends with public profiles yet</option>`}</select>
          </label>
          <button id="points-graph-add" class="button button-outline" type="button">Add to graph</button>
        </div>
        <div class="points-graph-competitions" role="group" aria-label="Competition">${competitionPills}</div>
        <div id="points-graph-legend" class="points-graph-legend"></div>
        <div id="points-graph-chart" class="points-graph-chart"><p class="member-note">Loading graph…</p></div>
      </section>

      <div class="points-summary-grid">
        <section class="member-panel points-total-panel" aria-label="Community Points total">
          <span class="points-stat-label">COMMUNITY POINTS</span>
          <strong class="points-total">${formatPoints(totalPoints)}</strong>
          <span class="member-note">Combined across all competitions</span>
        </section>
        <section class="member-panel points-level-panel" aria-label="Current level">
          <span class="points-stat-label">CURRENT LEVEL</span>
          <strong class="points-level">${escapeHtml(summary.member_level)}</strong>
          ${summary.member_rank === null || summary.member_rank === undefined ? "" : `          <span class="member-note">Community leaderboard rank #${escapeHtml(summary.member_rank)}</span>`}
        </section>
        <section class="member-panel points-next-panel" aria-label="Points to next level">
          <span class="points-stat-label">NEXT LEVEL</span>
          <strong class="points-total">${formatPoints(pointsToNext)}</strong>
          <span class="member-note">Community Points to level ${escapeHtml(Number(summary.member_level) + 1)}</span>
          <div class="points-progress" role="progressbar" aria-label="Progress towards next level" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${Math.round(progressPercent)}">
            <span style="width: ${progressPercent}%"></span>
          </div>
        </section>
      </div>

      <section class="member-panel points-breakdown-panel" aria-labelledby="points-breakdown-title">
        <div class="member-kicker">COMMUNITY POINTS</div>
        <h2 id="points-breakdown-title">Competition breakdown</h2>
        <p class="member-copy">These totals are the Community Points contributed by each competition. Open a competition to see the Community Points awarded in each season.</p>
        ${renderCompetitionBreakdown(breakdown)}
      </section>

      <section class="member-panel points-history-panel" aria-labelledby="points-history-title">
        <div class="member-kicker">RECENT PROGRESS</div>
        <h2 id="points-history-title">Community Points and level history</h2>
        <p class="member-copy">Community Points changes are linked to the competition results that changed. Level-ups remain here as permanent events, with the date and time they were recorded.</p>
        ${renderPointsActivity(pointsActivity || [], pointsActivityError, showAllPointsHistory)}
      </section>

      <section class="member-panel points-powers-panel" aria-labelledby="points-powers-title">
        <div class="member-kicker">YOUR LEVEL REWARDS</div>
        <h2 id="points-powers-title">Powers you have unlocked</h2>
        <p class="member-copy">${summary.is_admin ? "Administrators automatically have every active power, regardless of level." : "This list shows only live powers available at your current level."}</p>
        ${renderUnlockedPowers(unlockedPowers)}
      </section>

      <section class="member-panel" aria-labelledby="my-competitions-anchor-title">
        <div class="member-kicker">YOUR SEASONS</div>
        <h2 id="my-competitions-anchor-title">My competitions</h2>
        ${competitionsHtml}
      </section>
    </section>
  `;
}

export function connectMemberPointsControls(supabase, onChange) {
  const page = document.querySelector(".points-page");
  if (!page) return;
  page.addEventListener("click", async (event) => {
    const toggleButton = event.target.closest(".points-history-toggle");
    if (toggleButton) {
      showAllPointsHistory = toggleButton.dataset.showAll !== "true";
      await onChange();
      return;
    }

    if (event.target.closest("#points-graph-add")) {
      const select = document.querySelector("#points-graph-friend-select");
      const playerKey = select?.value || "";
      const name = select?.selectedOptions?.[0]?.textContent?.trim() || "Friend";
      if (graphPeers.length >= 8) {
        const chartElement = document.querySelector("#points-graph-chart");
        if (chartElement) {
          chartElement.innerHTML = `<p class="member-note">The graph compares up to 8 friends at a time — remove someone from the legend to add another.</p>`;
        }
        return;
      }
      if (
        playerKey &&
        !graphPeers.some((peer) => peer.playerKey === playerKey)
      ) {
        graphPeers.push({ playerKey, name });
      }
      await refreshGraph(supabase);
      return;
    }

    const removeButton = event.target.closest("[data-graph-remove]");
    if (removeButton) {
      graphPeers = graphPeers.filter(
        (peer) => peer.playerKey !== removeButton.dataset.graphRemove,
      );
      await refreshGraph(supabase);
      return;
    }

    const competitionButton = event.target.closest("[data-graph-competition]");
    if (competitionButton) {
      graphCompetition = competitionButton.dataset.graphCompetition || null;
      document
        .querySelectorAll("[data-graph-competition]")
        .forEach((button) =>
          button.classList.toggle("is-active", button === competitionButton),
        );
      await refreshGraph(supabase);
    }
  });
  refreshGraph(supabase);
}
