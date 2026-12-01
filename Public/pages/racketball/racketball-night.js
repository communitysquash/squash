export function renderRacketballNight() {
  return `
    <article class="public-page team-training-page">
      <header class="public-page-heading">
        <p class="public-eyebrow">RACKETBALL · WEEKLY CLUB NIGHT</p>
        <h1>Racketball Night</h1>
        <p class="public-lede">
          Friendly, light-hearted games with friends, open to all standards.
        </p>
      </header>

      <section class="training-session" aria-label="Racketball Night details">
        <div class="training-session-time">
          <span class="training-label">WHEN</span>
          <strong>Thursday</strong>
          <span class="training-time">19:00 <span aria-hidden="true">–</span> 21:00</span>
        </div>
        <div class="training-session-price">
          <span class="training-label">COST</span>
          <strong>Free <span class="training-price-qualifier">for members</span></strong>
          <span class="training-price-note">£8.75 for non-members</span>
        </div>
        <div class="training-session-coach">
          <span class="training-label">COACH</span>
          <strong>Paul Holdway</strong>
          <span class="training-coach-note">Racketball coach</span>
        </div>
      </section>

      <section class="training-approach" aria-labelledby="racketball-night-approach-title">
        <div>
          <p class="public-eyebrow">HOW IT WORKS</p>
          <h2 id="racketball-night-approach-title">Handicapped games, friendly competition</h2>
        </div>
        <p>
          Play a series of handicapped racketball games. Your handicap changes
          each time you win or lose a match, keeping games enjoyable and
          competitive for all standards. Come along for a fun, friendly and
          light-hearted evening on court.
        </p>
      </section>
    </article>
  `;
}
