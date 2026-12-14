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

let isInitialized = false;

export function setupPageTabsControls() {
  if (isInitialized) return;
  isInitialized = true;

  document.addEventListener("click", (event) => {
    const scrollLeftBtn = event.target.closest(".page-tabs-scroll-left");
    const scrollRightBtn = event.target.closest(".page-tabs-scroll-right");
    const toggleBtn = event.target.closest(".page-tabs-toggle-btn");
    const pageTab = event.target.closest(".page-tab");

    if (scrollLeftBtn) {
      const wrapper = scrollLeftBtn.closest(".page-tabs-wrapper");
      const inner = wrapper?.querySelector(".page-tabs-inner");
      if (inner) {
        inner.scrollBy({ left: -240, behavior: "smooth" });
      }
    } else if (scrollRightBtn) {
      const wrapper = scrollRightBtn.closest(".page-tabs-wrapper");
      const inner = wrapper?.querySelector(".page-tabs-inner");
      if (inner) {
        inner.scrollBy({ left: 240, behavior: "smooth" });
      }
    } else if (toggleBtn) {
      const nav =
        toggleBtn.closest(".page-navigation") ||
        toggleBtn.closest(".page-tabs-wrapper");
      if (nav) {
        nav.classList.toggle("is-expanded");
        updateTabsOverflowState(nav);
      }
    } else if (pageTab) {
      const nav = pageTab.closest(".page-navigation");
      if (nav && nav.classList.contains("is-expanded")) {
        nav.classList.remove("is-expanded");
        updateTabsOverflowState(nav);
      }
    }
  });

  document.addEventListener(
    "scroll",
    (event) => {
      if (
        event.target &&
        event.target.classList &&
        event.target.classList.contains("page-tabs-inner")
      ) {
        const nav =
          event.target.closest(".page-navigation") ||
          event.target.closest(".page-tabs-wrapper");
        if (nav) updateTabsOverflowState(nav);
      }
    },
    { capture: true, passive: true },
  );

  window.addEventListener("resize", () => {
    document
      .querySelectorAll(".page-navigation")
      .forEach((nav) => updateTabsOverflowState(nav));
  });
}

export function updateTabsOverflowState(nav) {
  if (!nav) return;
  const wrapper = nav.querySelector(".page-tabs-wrapper");
  const inner = nav.querySelector(".page-tabs-inner");
  const scrollLeftBtn = nav.querySelector(".page-tabs-scroll-left");
  const scrollRightBtn = nav.querySelector(".page-tabs-scroll-right");
  const toggleBtn = nav.querySelector(".page-tabs-toggle-btn");
  const toggleText = nav.querySelector(".page-tabs-toggle-text");

  if (!inner || !wrapper) return;

  const isExpanded = nav.classList.contains("is-expanded");
  const scrollLeft = inner.scrollLeft;
  const scrollWidth = inner.scrollWidth;
  const clientWidth = inner.clientWidth;
  const hasOverflow = scrollWidth - clientWidth > 3;

  if (toggleBtn) {
    toggleBtn.hidden = !isExpanded && !hasOverflow;
    toggleBtn.setAttribute("aria-expanded", String(isExpanded));
    if (isExpanded) {
      if (toggleText) toggleText.textContent = "Collapse";
      toggleBtn.setAttribute("title", "Collapse tabs view");
      toggleBtn.classList.add("is-active");
    } else {
      if (toggleText) toggleText.textContent = "All tabs";
      toggleBtn.setAttribute("title", "View all tabs");
      toggleBtn.classList.remove("is-active");
    }
  }

  if (isExpanded) {
    if (scrollLeftBtn) scrollLeftBtn.hidden = true;
    if (scrollRightBtn) scrollRightBtn.hidden = true;
    wrapper.classList.remove("has-overflow-left", "has-overflow-right");
  } else {
    if (scrollLeftBtn) scrollLeftBtn.hidden = !hasOverflow || scrollLeft <= 5;
    if (scrollRightBtn)
      scrollRightBtn.hidden =
        !hasOverflow || scrollLeft >= scrollWidth - clientWidth - 5;

    wrapper.classList.toggle("has-overflow-left", hasOverflow && scrollLeft > 5);
    wrapper.classList.toggle(
      "has-overflow-right",
      hasOverflow && scrollLeft < scrollWidth - clientWidth - 5,
    );
  }
}

export function scrollActiveTabIntoView(nav) {
  if (!nav) return;
  setupPageTabsControls();
  requestAnimationFrame(() => {
    const activeTab = nav.querySelector(".page-tab.is-active");
    const inner = nav.querySelector(".page-tabs-inner");
    if (activeTab && inner && !nav.classList.contains("is-expanded")) {
      const tabLeft = activeTab.offsetLeft;
      const tabWidth = activeTab.offsetWidth;
      const currentLeft = inner.scrollLeft;
      const innerWidth = inner.clientWidth;
      if (tabLeft < currentLeft || tabLeft + tabWidth > currentLeft + innerWidth) {
        const targetScroll = tabLeft - innerWidth / 2 + tabWidth / 2;
        inner.scrollTo({ left: Math.max(0, targetScroll), behavior: "auto" });
      }
    }
    updateTabsOverflowState(nav);
  });
}

export function renderPageTabs(pages, activePageId) {
  setupPageTabsControls();
  if (!pages || !pages.length) return "";
  return `
    <div class="page-tabs-wrapper">
      <button type="button" class="page-tabs-scroll-btn page-tabs-scroll-left" aria-label="Scroll tabs left" hidden title="Scroll left">
        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m15 18-6-6 6-6"/></svg>
      </button>
      <div class="page-tabs-inner" role="tablist" aria-label="Pages in this section">
        ${pages
          .map(
            (page) => `
              <button
                class="page-tab${page.id === activePageId ? " is-active" : ""}"
                type="button"
                role="tab"
                id="page-${page.id}"
                aria-selected="${page.id === activePageId}"
                aria-controls="page-content"
                data-page-id="${page.id}"
              >${escapeHtml(page.label)}</button>
            `,
          )
          .join("")}
      </div>
      <button type="button" class="page-tabs-scroll-btn page-tabs-scroll-right" aria-label="Scroll tabs right" hidden title="Scroll right">
        <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m9 18 6-6-6-6"/></svg>
      </button>
      <button type="button" class="page-tabs-toggle-btn" aria-label="Toggle all tabs view" aria-expanded="false" hidden title="View all tabs">
        <span class="page-tabs-toggle-text">All tabs</span>
        <svg class="page-tabs-toggle-icon" width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6"/></svg>
      </button>
    </div>
  `;
}
