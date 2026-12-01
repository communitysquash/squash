export function renderCurryShield() {
  return `
    <article class="public-page team-training-page">
      <header class="public-page-heading">
        <p class="public-eyebrow">EVENTS · ANNUAL FRIENDLY</p>
        <h1>Curry Shield</h1>
        <p class="public-lede">
          A much-loved annual get-together bringing two teams together for
          friendly squash and a curry.
        </p>
      </header>

      <section class="training-session" aria-label="Curry Shield event details">
        <div class="training-session-time">
          <span class="training-label">WHEN</span>
          <strong>29 December</strong>
          <span class="training-time">Annual event</span>
        </div>
        <div class="training-session-price">
          <span class="training-label">COST</span>
          <strong>TBA</strong>
          <span class="training-price-note">Details to be confirmed</span>
        </div>
        <div class="training-session-coach">
          <span class="training-label">ORGANISED BY</span>
          <strong>To be confirmed</strong>
          <span class="training-coach-note">Event organiser</span>
        </div>
      </section>

      <section class="training-approach" aria-labelledby="curry-shield-about-title">
        <div>
          <p class="public-eyebrow">THE EVENT</p>
          <h2 id="curry-shield-about-title">Squash, teams and a curry</h2>
        </div>
        <p>
          An annual friendly squash match between two teams, followed by a
          curry. It’s always great fun and a brilliant chance to enjoy some
          team spirit on and off the court.
        </p>
      </section>
    </article>
  `;
}
