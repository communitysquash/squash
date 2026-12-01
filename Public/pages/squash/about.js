import { renderGuestbook } from "../guestbook.js";

export function renderAbout() {
  return `
    <article class="public-page about-page">
      <header class="about-hero">
        <p class="public-eyebrow">WELCOME TO THE COMMUNITY</p>
        <h1>Good games.<br /><span>Good people.</span></h1>
        <p class="public-lede">
          The Squash Community is a place to play, learn and stay connected —
          whether you’re picking up a racket for the first time or have been
          playing for years.
        </p>
        <button class="about-explore-link" type="button" data-page-id="team-training">
          Explore squash sessions <span aria-hidden="true">→</span>
        </button>
        <div class="about-hero-stamp" aria-hidden="true">
          <span>PLAY</span><strong>YOUR</strong><span>GAME</span>
        </div>
      </header>

      <section class="about-intro" aria-labelledby="about-intro-title">
        <div>
          <p class="public-eyebrow">MORE THAN A MATCH</p>
          <h2 id="about-intro-title">A place for every kind of player</h2>
        </div>
        <p>
          We believe the best communities are built one game at a time. Find
          coaching to grow your confidence, friendly sessions to meet new
          playing partners, and competitions that make every rally count.
          Improve at your own pace, cheer each other on, and enjoy being part
          of the game.
        </p>
      </section>

      <section class="about-pillars" aria-label="What you can find here">
        <article class="about-pillar">
          <span class="about-pillar-number">01</span>
          <h3>Find your next game</h3>
          <p>From welcoming first steps to regular matchplay, there’s room to get involved at every standard.</p>
        </article>
        <article class="about-pillar">
          <span class="about-pillar-number">02</span>
          <h3>Build your confidence</h3>
          <p>Learn new skills, work on your game and celebrate the progress that comes with showing up.</p>
        </article>
        <article class="about-pillar">
          <span class="about-pillar-number">03</span>
          <h3>Stay connected</h3>
          <p>Follow results, meet fellow players and be part of a community that makes time on court more fun.</p>
        </article>
      </section>

      <section class="about-closing">
        <p class="public-eyebrow">YOUR COURT IS WAITING</p>
        <h2>Bring your racket.<br />We’ll bring the good company.</h2>
        <p>Explore the sessions and pages above, find something that suits you, and come be part of it.</p>
      </section>

      ${renderGuestbook()}
    </article>
  `;
}
