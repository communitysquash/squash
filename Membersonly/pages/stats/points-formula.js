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
        <h3>Points earned during the competition</h3>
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
  "1st place: 100 points",
  "2nd place: 80 points",
  "3rd place: 60 points",
  "4th place: 50 points",
];

export function renderSitePointsPage() {
  return `
    <section class="stats-results points-formula-page">
      <header class="stats-page-heading">
        <div>
          <p class="member-eyebrow">HOW PROGRESSION WORKS</p>
          <h1>Site Points</h1>
          <p class="member-copy">
            Site Points are accumulated from your progress across all the
            competitions on the website. Each competition contributes to one
            combined total, which determines your community leaderboard
            position and level.
          </p>
        </div>
      </header>

      <section class="points-formula-grid" aria-label="Ways to earn Site Points">
        ${renderFormulaCard(
          "Wednesday Handicap",
          "Weekly handicap competition",
          [
            "Win a match: 5 points",
            "Win the weekly competition: 10 points",
            "Finish runner-up in a week: 20 points",
            "Play in a week: 2 points",
          ],
          [
            "1st place: 250 points",
            "2nd place: 100 points",
            "3rd place: 75 points",
            "4th place: 60 points",
            "5th place: 50 points",
            "6th–10th place: 25 points",
            "11th–25th place: 10 points",
            "26th–50th place: 5 points",
          ],
        )}
        ${renderFormulaCard(
          "Junior Handicap",
          "Junior clubnight",
          ["Each point in your competition score: 1 Site Point"],
          commonPlacingBonuses,
        )}
        ${renderFormulaCard(
          "Racketball Handicap",
          "Racketball clubnight",
          ["Each point in your competition score: 3 Site Points"],
          commonPlacingBonuses,
        )}
        ${renderFormulaCard(
          "Generation Cup",
          "Junior competition",
          ["Each point in your competition score: 3 Site Points"],
          commonPlacingBonuses,
        )}
        ${renderFormulaCard(
          "Squash Levels Team Challenge",
          "Team competition",
          ["Each imported score point: 3 Site Points"],
          commonPlacingBonuses,
          "The existing importer reads a column named “Score”, while the spreadsheet labels this column “Points”. This mismatch may mean the score-based points are not counted; the historic calculation is preserved.",
        )}
        ${renderFormulaCard(
          "Box Leagues",
          "All-time league results",
          [
            "Each season played: 3 points",
            "Each match played: 1 point",
            "Each match won: 3 points",
            "Each league point: 5 points",
            "Each league championship: 100 points",
            "Highest-box bonus: 50 points for box 1, reduced by 5 points for each lower box, to a minimum of 0",
          ],
          [],
          "Box Leagues do not have a separate placing bonus.",
        )}
      </section>

      <section class="points-formula-level-note" aria-label="Levels and leaderboard">
        <span class="points-formula-icon" aria-hidden="true">↗</span>
        <p>
          Your combined Site Points total is used to calculate your level and
          your place on the community leaderboard. Competition points shown
          on individual stats pages remain separate from this combined Site
          Points total.
        </p>
        <a class="button button-outline" href="#page-leaderboard" data-page-id="leaderboard">View leaderboard</a>
      </section>
    </section>
  `;
}
