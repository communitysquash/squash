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

function detailBox(label, value, note, valueClass, noteClass) {
  if (!String(value || "").trim()) return "";
  return `
        <div class="${valueClass}">
          <span class="training-label">${label}</span>
          <strong>${escapeHtml(value)}</strong>
          ${String(note || "").trim() ? `<span class="${noteClass}">${escapeHtml(note)}</span>` : ""}
        </div>`;
}

export function renderCoachSessionPage(session) {
  if (!session) return "";
  const pageId = String(session.page_id || "coach-session").replace(/[^a-z0-9-]/gi, "-");
  const title = String(session.tab_name || session.title2_describer || "Session");
  const boxes = [
    detailBox(
      "WHEN",
      session.when_value,
      session.when_note,
      "training-session-time",
      "training-time",
    ),
    detailBox(
      "COST",
      session.cost_value,
      session.cost_note,
      "training-session-price",
      "training-price-note",
    ),
    detailBox(
      "COACH",
      session.coach_value,
      session.coach_note,
      "training-session-coach",
      "training-coach-note",
    ),
  ].join("");
  const hasFootnote = [session.footnote_lime, session.footnote_title, session.footnote_describer]
    .some((value) => String(value || "").trim());

  return `
    <article class="public-page team-training-page">
      <header class="public-page-heading">
        ${String(session.title1_overview || "").trim() ? `<p class="public-eyebrow">${escapeHtml(session.title1_overview)}</p>` : ""}
        <h1>${escapeHtml(session.title2_describer || title)}</h1>
        ${String(session.description || "").trim() ? `
        <p class="public-lede">
          ${escapeHtml(session.description)}
        </p>` : ""}
      </header>
      ${boxes ? `
      <section class="training-session" aria-label="${escapeHtml(title)} session details">${boxes}
      </section>` : ""}
      ${hasFootnote ? `
      <section class="training-approach" aria-labelledby="${pageId}-approach-title">
        <div>
          ${String(session.footnote_lime || "").trim() ? `<p class="public-eyebrow">${escapeHtml(session.footnote_lime)}</p>` : ""}
          ${String(session.footnote_title || "").trim() ? `<h2 id="${pageId}-approach-title">${escapeHtml(session.footnote_title)}</h2>` : ""}
        </div>
        ${String(session.footnote_describer || "").trim() ? `
        <p>
          ${escapeHtml(session.footnote_describer)}
        </p>` : ""}
      </section>` : ""}
    </article>
  `;
}
