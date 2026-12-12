import { competitionPointsLabel } from "../competition-points.js";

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
  if (value === null || value === undefined || value === "") return "—";
  const number = Number(value);
  return Number.isFinite(number) ? number.toLocaleString() : escapeHtml(value);
}

function renderCompetitionCard(rows) {
  const ownResult = rows.find((row) => row.is_your_result);
  const score = ownResult.details?.score ?? ownResult.details?.points;
  const scoreLabel =
    ownResult.details?.score !== undefined &&
    ownResult.details?.score !== null &&
    ownResult.details?.score !== ""
      ? competitionPointsLabel(ownResult.competition_id)
      : ownResult.details?.points !== undefined &&
          ownResult.details?.points !== null &&
          ownResult.details?.points !== ""
        ? competitionPointsLabel(ownResult.competition_id)
        : "Community Points";
  const place = ownResult.rank_position;

  return `
    <article class="member-panel my-competition-card">
      <header class="my-competition-heading">
        <div>
          <div class="member-kicker">${escapeHtml(ownResult.season)}</div>
          <h2>${escapeHtml(ownResult.competition)}</h2>
        </div>
        <div class="my-competition-place">
          <span>YOUR SEASON RANK</span>
          <strong>#${escapeHtml(place)}</strong>
          <small>All-time rank #${escapeHtml(ownResult.all_time_rank ?? "—")}</small>
        </div>
      </header>
      <p class="member-copy my-competition-score">
        ${escapeHtml(scoreLabel)}: <strong>${formatNumber(score ?? ownResult.points)}</strong>
        <span>·</span> Community Points: <strong>${formatNumber(ownResult.points)}</strong>
      </p>
      <p class="member-note">Your calculated season rank, all-time rank, and the 10 nearby ranked players are shown where available.</p>
      <div class="table-wrap">
        <table class="member-table my-competition-table">
          <thead>
            <tr>
              <th scope="col">Season rank</th>
              <th scope="col">All-time rank</th>
              <th scope="col">Player</th>
              <th scope="col">${escapeHtml(competitionPointsLabel(ownResult.competition_id))}</th>
              <th scope="col">Community Points</th>
            </tr>
          </thead>
          <tbody>
            ${rows
              .map((row) => {
                const rowScore = row.details?.score ?? row.details?.points;
                const rowPlace = row.rank_position;
                return `
                  <tr${row.is_your_result ? ' class="my-competition-own-row" aria-current="true"' : ""}>
                    <td>#${escapeHtml(rowPlace)}</td>
                    <td>#${escapeHtml(row.all_time_rank ?? "—")}</td>
                    <td>${row.is_your_result ? "You" : escapeHtml(row.player_name)}</td>
                    <td>${formatNumber(rowScore)}</td>
                    <td>${formatNumber(row.points)}</td>
                  </tr>
                `;
              })
              .join("")}
          </tbody>
        </table>
      </div>
    </article>
  `;
}

export async function renderMyCompetitions(supabase, profile) {
  if (!profile.player_key) {
    return `
      <section class="member-page" aria-labelledby="my-competitions-title">
        <header class="member-heading">
          <div>
            <p class="member-eyebrow">YOUR COMPETITION HISTORY</p>
            <h1 id="my-competitions-title">My Competitions</h1>
            <p class="member-copy">Your standings and the players ranked around you.</p>
          </div>
        </header>
        <div class="stats-empty">
          <span class="stats-empty-mark" aria-hidden="true">01</span>
          <h2>Your player profile is not linked yet</h2>
          <p>An administrator can link your member account to your competition player profile. Your standings will appear here once it is linked.</p>
        </div>
      </section>
    `;
  }

  const { data, error } = await supabase.rpc("my_competition_neighborhoods");
  if (error) {
    console.error("My competitions load failed:", error.message);
    return `
      <section class="member-page" aria-labelledby="my-competitions-title">
        <header class="member-heading">
          <div>
            <p class="member-eyebrow">YOUR COMPETITION HISTORY</p>
            <h1 id="my-competitions-title">My Competitions</h1>
            <p class="member-copy">Your standings and the players ranked around you.</p>
          </div>
        </header>
        <section class="member-panel">
          <p class="member-error">Your competition standings could not be loaded. Please check that the latest member competitions database update has been applied, then try again.</p>
        </section>
      </section>
    `;
  }

  const groups = new Map();
  (data || []).filter((row) => row.competition_id !== "titles").forEach((row) => {
    const key = `${row.competition_id}\u0000${row.season}`;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(row);
  });

  const cards = [...groups.values()]
    .map((rows) =>
      rows.sort((left, right) => Number(left.rank_position) - Number(right.rank_position)),
    )
    .sort(
      (left, right) =>
        right[0].season.localeCompare(left[0].season) ||
        left[0].competition.localeCompare(right[0].competition),
    );

  return `
    <section class="member-page" aria-labelledby="my-competitions-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">YOUR COMPETITION HISTORY</p>
          <h1 id="my-competitions-title">My Competitions</h1>
          <p class="member-copy">Your place, score, and the ranked players immediately around you in each competition season.</p>
        </div>
        ${cards.length ? `<span class="stats-count">${cards.length} competition${cards.length === 1 ? "" : "s"}</span>` : ""}
      </header>
      ${
        cards.length
          ? `<div class="my-competitions-list">${cards.map(renderCompetitionCard).join("")}</div>`
          : `<div class="stats-empty">
               <span class="stats-empty-mark" aria-hidden="true">01</span>
               <h2>No competition scores found yet</h2>
               <p>Your competition standings will appear here after results have been imported for your linked player profile.</p>
             </div>`
      }
      <p class="member-note">Players who have chosen to hide their name are shown as “Anonymous player.” Your own row is labelled “You.”</p>
    </section>
  `;
}
