import {
  competitionName,
  competitionPointsLabel,
} from "../competition-points.js";
import { mergeDuplicateTitleActivity } from "../stats/player-profile/utils.js";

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

function formatPoints(value) {
  const points = Number(value ?? 0);
  return Number.isFinite(points) ? points.toLocaleString() : "0";
}

let showAllPointsHistory = false;

function renderPointsActivity(activity, error, showAllHistory) {
  if (error) {
    return '<p class="member-error">Your progress history could not be loaded. Check that migration 020 has been applied.</p>';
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
                  ${escapeHtml(competitionName(event.competition))}: +${formatPoints(event.points_gained)} ${escapeHtml(competitionPointsLabel(event.competition))}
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
              <thead><tr><th scope="col">Season</th><th scope="col">Community Points earned</th></tr></thead>
              <tbody>
                ${(competition.seasons || []).map((season) => `
                  <tr><td>${escapeHtml(season.season)}</td><td>${formatPoints(season.points)}</td></tr>
                `).join("")}
              </tbody>
              <tfoot><tr><th scope="row">Community Points from competition</th><th>${formatPoints(competition.total_points)}</th></tr></tfoot>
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

export async function renderMemberPoints(supabase) {
  const { data: rows, error } = await supabase.rpc("community_points_summary");
  if (error) {
    console.error("Member points load failed:", error.message);
    return `
      <section class="member-page" aria-labelledby="points-title">
        <header class="member-heading">
          <div>
            <p class="member-eyebrow">YOUR PROGRESSION</p>
            <h1 id="points-title">Points</h1>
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
              <h1 id="points-title">Points</h1>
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
            <h1 id="points-title">Points</h1>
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
          <h1 id="points-title">Points</h1>
          <p class="member-copy">A breakdown of your Community Points, level progress, and powers already unlocked.</p>
        </div>
      </header>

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
    </section>
  `;
}

export function connectMemberPointsControls(onChange) {
  const page = document.querySelector(".points-page");
  if (!page) return;
  page.addEventListener("click", async (event) => {
    const button = event.target.closest(".points-history-toggle");
    if (!button) return;
    showAllPointsHistory = button.dataset.showAll !== "true";
    await onChange();
  });
}
