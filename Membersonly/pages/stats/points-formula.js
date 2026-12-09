function renderFormulaCard(title, subtitle, scoring, placingBonuses = [], note = "") {
  return `
    <article class="points-formula-card">
      <div class="points-formula-card-heading">
        <span class="points-formula-icon" aria-hidden="true">+</span>
        <div>
          <h2>${title}</h2>
          <p>${subtitle}</p>
        </div>
      </div>
      <div class="points-formula-list">
        <h3>Community Points earned through this competition</h3>
        <ul>${scoring.map((line) => `<li>${line}</li>`).join("")}</ul>
      </div>
      ${placingBonuses.length
        ? `<div class="points-formula-list points-formula-bonuses">
            <h3>End-of-season placing bonuses</h3>
            <ul>${placingBonuses.map((line) => `<li>${line}</li>`).join("")}</ul>
          </div>`
        : ""}
      ${note ? `<p class="points-formula-note">${note}</p>` : ""}
    </article>
  `;
}

const commonPlacingBonuses = [
  "1st place: 100 Community Points",
  "2nd place: 80 Community Points",
  "3rd place: 60 Community Points",
  "4th place: 50 Community Points",
];

export function renderCommunityPointsPage() {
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
            "Win a match: 5 Community Points",
            "Win the weekly competition: 10 Community Points",
            "Finish runner-up in a week: 20 Community Points",
            "Play in a week: 2 Community Points",
          ],
          [
            "1st place: 250 Community Points",
            "2nd place: 100 Community Points",
            "3rd place: 75 Community Points",
            "4th place: 60 Community Points",
            "5th place: 50 Community Points",
            "6th–10th place: 25 Community Points",
            "11th–25th place: 10 Community Points",
            "26th–50th place: 5 Community Points",
          ],
        )}
        ${renderFormulaCard(
          "Junior Handicap",
          "Junior clubnight",
          ["Each point in your Junior Handicap score: 1 Community Point"],
          commonPlacingBonuses,
        )}
        ${renderFormulaCard(
          "Racketball Handicap",
          "Racketball clubnight",
          ["Each point in your Racketball Handicap score: 3 Community Points"],
          commonPlacingBonuses,
        )}
        ${renderFormulaCard(
          "Generation Cup",
          "Junior competition",
          ["Each point in your Generation Cup score: 3 Community Points"],
          commonPlacingBonuses,
        )}
        ${renderFormulaCard(
          "Squash Levels Team Challenge",
          "Team competition",
          ["Each imported score point: 3 Community Points"],
          commonPlacingBonuses,
          "The existing importer reads a column named “Score”, while the spreadsheet labels this column “Points”. This mismatch may mean the score-based points are not counted; the historic calculation is preserved.",
        )}
        ${renderFormulaCard(
          "Box Leagues",
          "All-time league results",
          [
            "Each season played: 3 Community Points",
            "Each match played: 1 Community Point",
            "Each match won: 3 Community Points",
            "Each league point: 5 Community Points",
            "Each league championship: 100 Community Points",
            "Highest-box bonus: 50 Community Points for box 1, reduced by 5 Community Points for each lower box, to a minimum of 0",
          ],
          [],
          "Box Leagues do not have a separate placing bonus.",
        )}
      </section>

      <section class="points-formula-level-note" aria-label="Levels and leaderboard">
        <span class="points-formula-icon" aria-hidden="true">↗</span>
        <p>
          Your combined Community Points total is used to calculate your level
          and your place on the community leaderboard. Competition points
          shown in individual results are different from the Community Points
          added to your combined total.
        </p>
        <a class="button button-outline" href="#page-leaderboard" data-page-id="leaderboard">View leaderboard</a>
      </section>
    </section>
  `;
}
