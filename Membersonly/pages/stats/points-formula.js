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
  const points = Number(value);
  return Number.isFinite(points) ? points.toLocaleString() : "0";
}

function ordinal(value) {
  const place = Number(value);
  const suffix = place % 100 >= 11 && place % 100 <= 13
    ? "th"
    : ({ 1: "st", 2: "nd", 3: "rd" }[place % 10] || "th");
  return `${formatPoints(place)}${suffix}`;
}

function renderFormulaCard(title, subtitle, scoring, bonuses = [], note = "") {
  return `
    <article class="points-formula-card">
      <div class="points-formula-card-heading">
        <span class="points-formula-icon" aria-hidden="true">+</span>
        <div>
          <h2>${escapeHtml(title)}</h2>
          <p>${escapeHtml(subtitle)}</p>
        </div>
      </div>
      <div class="points-formula-list">
        <h3>Community Points earned through this competition</h3>
        <ul>${scoring.map((line) => `<li>${line}</li>`).join("")}</ul>
      </div>
      ${bonuses.length
        ? `<div class="points-formula-list points-formula-bonuses">
            <h3>End-of-season placing bonuses</h3>
            <ul>${bonuses.map((line) => `<li>${line}</li>`).join("")}</ul>
          </div>`
        : ""}
      ${note ? `<p class="points-formula-note">${note}</p>` : ""}
    </article>
  `;
}

function placementLines(placements = {}) {
  return Object.entries(placements)
    .sort(([first], [second]) => Number(first) - Number(second))
    .map(([place, points]) =>
      `${ordinal(place)} place: ${formatPoints(points)} Community Points`,
    );
}

function rangeLines(ranges = []) {
  return ranges.map(({ minimum, maximum, points }) =>
    `${formatPoints(minimum)}–${formatPoints(maximum)} place: ${formatPoints(points)} Community Points`,
  );
}

function renderBonuses(placements = {}, ranges = []) {
  return [...placementLines(placements), ...rangeLines(ranges)];
}

export function renderCommunityPointsPage(rules) {
  if (!rules?.competitions) {
    throw new Error("Community Points rules are not available.");
  }
  const competitions = rules.competitions;
  const wednesday = competitions.peteroberts || {};
  const junior = competitions.juniorclubnight || {};
  const sltc = competitions.sltc || {};
  const teams = competitions.teams || {};
  const racketball = competitions.racketballclubnight || {};
  const box = competitions.boxleagues || {};
  const generationCup = competitions.generationcup || {};
  const boxBonuses = Object.entries(box.highest_league_bonus || {})
    .sort(([first], [second]) => Number(first) - Number(second))
    .map(([league, points]) =>
      `Highest league reached: Box ${formatPoints(league)} — ${formatPoints(points)} Community Points`,
    );
  const teamMultipliers = Object.entries(teams.team_multipliers || {})
    .sort(([first], [second]) => Number(first) - Number(second))
    .map(([team, multiplier]) =>
      `${ordinal(team)} team multiplier: ×${formatPoints(multiplier)}`,
    );

  return `
    <section class="stats-results points-formula-page">
      <header class="stats-page-heading">
        <div>
          <p class="member-eyebrow">HOW PROGRESSION WORKS</p>
          <h1>Community Points</h1>
          <p class="member-copy">
            Community Points are accumulated from your progress across all the
            competitions on the website. Each competition contributes to one
            combined total, which determines your community leaderboard
            position and level.
          </p>
        </div>
      </header>

      <section class="points-formula-grid" aria-label="Ways to earn Community Points">
        ${renderFormulaCard(
          "Wednesday Handicap",
          "Weekly handicap competition",
          [
            `Win a match: ${formatPoints(wednesday.win_match)} Community Points`,
            `Win the weekly competition: ${formatPoints(wednesday.weekly_wins)} Community Points`,
            `Finish runner-up in a week: ${formatPoints(wednesday.weekly_runner_up)} Community Points`,
            `Play in a week: ${formatPoints(wednesday.weeks_played)} Community Points`,
          ],
          renderBonuses(wednesday.season_placements, wednesday.season_ranges),
        )}
        ${renderFormulaCard(
          "Junior Handicap",
          "Junior clubnight",
          [
            `Each week played: ${formatPoints(junior.each_week_played)} Community Points`,
            `Each point scored: ${formatPoints(junior.each_point)} Community Points`,
          ],
          placementLines(junior.season_placements),
        )}
        ${renderFormulaCard(
          "Racketball Handicap",
          "Racketball clubnight",
          [`Each point scored: ${formatPoints(racketball.each_point)} Community Points`],
          placementLines(racketball.season_placements),
        )}
        ${renderFormulaCard(
          "Generation Cup",
          "Junior competition",
          [`Each point scored: ${formatPoints(generationCup.each_point)} Community Points`],
          placementLines(generationCup.season_placements),
        )}
        ${renderFormulaCard(
          "Squash Levels Team Challenge",
          "Team competition",
          [`Each imported point: ${formatPoints(sltc.each_point)} Community Points`],
          placementLines(sltc.season_placements),
        )}
        ${renderFormulaCard(
          "Teams",
          "Main, Ladies and Racketball team match appearances",
          [
            `Each match played: ${formatPoints(teams.matches_played)} base Community Points`,
            `Each game won: ${formatPoints(teams.games_won)} base Community Points`,
            `Each match won: ${formatPoints(teams.matches_won)} base Community Points`,
            ...teamMultipliers,
          ],
          [],
          "The base points for each match are multiplied by that match’s team. A player’s matches for different teams are calculated separately.",
        )}
        ${renderFormulaCard(
          "Box Leagues",
          "All-time league results",
          [
            `Each season played: ${formatPoints(box.seasons_played)} Community Points`,
            `Each match played: ${formatPoints(box.matches_played)} Community Points`,
            `Each match won: ${formatPoints(box.matches_won)} Community Points`,
            `Each league point: ${formatPoints(box.league_points)} Community Points`,
            `Each league championship: ${formatPoints(box.league_championships)} Community Points`,
            ...boxBonuses,
          ],
          [],
          "Box Leagues do not have a separate placing bonus.",
        )}
      </section>

      <section class="points-formula-level-note" aria-label="Levels and leaderboard">
        <span class="points-formula-icon" aria-hidden="true">↗</span>
        <p>
          Community Points are rounded down to whole numbers. Your combined
          total determines your level and place on the community leaderboard.
        </p>
        <a class="button button-outline" href="#page-leaderboard" data-page-id="leaderboard">View leaderboard</a>
      </section>
    </section>
  `;
}
