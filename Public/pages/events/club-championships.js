export function renderClubChampionships() {
  return `
    <article class="public-page team-training-page">
      <header class="public-page-heading">
        <p class="public-eyebrow">EVENTS · END OF SEASON</p>
        <h1>Club Championships</h1>
        <p class="public-lede">
          The annual club championships bring the season to a close with
          competitive squash and a chance to celebrate together.
        </p>
      </header>

      <section class="training-session" aria-label="Club Championships event details">
        <div class="training-session-time">
          <span class="training-label">WHEN</span>
          <strong>Finals · 23 April</strong>
          <span class="training-time">Annual event</span>
        </div>
        <div class="training-session-price">
          <span class="training-label">COST</span>
          <strong>Free</strong>
          <span class="training-price-note">No entry cost</span>
        </div>
        <div class="training-session-coach">
          <span class="training-label">ORGANISED BY</span>
          <strong>To be confirmed</strong>
          <span class="training-coach-note">Event organiser</span>
        </div>
      </section>

      <section class="training-approach" aria-labelledby="club-championships-about-title">
        <div>
          <p class="public-eyebrow">THE EVENT</p>
          <h2 id="club-championships-about-title">A fitting finish to the season</h2>
        </div>
        <p>
          The annual club championships finish with Finals Day on 23 April,
          followed by the team end-of-season dinner. Come along to compete,
          support your teammates and celebrate another season of squash.
        </p>
      </section>
    </article>
  `;
}
