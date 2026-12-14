import { enabledElements, memberAreaPath, sections } from "./config.js";
import { renderTitle } from "./elements/title/title.js";
import { renderLogin } from "./elements/login/login.js";
import { renderSignup } from "./elements/signup/signup.js";
import { renderSectionTabs } from "./elements/section/section.js";
import { renderPageTabs, scrollActiveTabIntoView } from "./elements/tabs/tabs.js";
import { renderPageContent } from "./pages/page-content.js";
import { loadCoachSessionPages } from "./coach-sessions.js";
import { connectGuestbook } from "./pages/guestbook.js";

const elements = {
  title: document.querySelector("#site-title"),
  login: document.querySelector("#account-area"),
  sectionTabs: document.querySelector("#section-navigation"),
  pageTabs: document.querySelector("#page-navigation"),
  pageContent: document.querySelector("#page-content"),
};

let activeSectionId = "squash";
let activePageId = sections[0].pages[0].id;

function getActiveSection() {
  return sections.find((section) => section.id === activeSectionId);
}

function getActivePage() {
  const section = getActiveSection();
  return section.pages.find((page) => page.id === activePageId);
}

function render() {
  if (enabledElements.title) {
    elements.title.innerHTML = renderTitle();
  }

  if (enabledElements.login || enabledElements.signup) {
    const accountParts = [];
    if (enabledElements.login) accountParts.push(renderLogin(memberAreaPath));
    if (enabledElements.signup) accountParts.push(renderSignup(memberAreaPath));
    elements.login.innerHTML = accountParts.join("");
  } else {
    elements.login.innerHTML = "";
  }

  if (enabledElements.sectionTabs) {
    elements.sectionTabs.innerHTML = renderSectionTabs(sections, activeSectionId);
  } else {
    elements.sectionTabs.innerHTML = "";
  }

  if (enabledElements.pageTabs) {
    elements.pageTabs.innerHTML = renderPageTabs(
      getActiveSection().pages,
      activePageId,
    );
    elements.pageTabs.hidden = false;
    scrollActiveTabIntoView(elements.pageTabs);
  } else {
    elements.pageTabs.innerHTML = "";
    elements.pageTabs.hidden = true;
  }

  elements.pageContent.innerHTML = enabledElements.pageContent
    ? renderPageContent(getActiveSection(), getActivePage())
    : "";

  if (
    enabledElements.pageContent &&
    activeSectionId === "squash" &&
    activePageId === "about"
  ) {
    void initializeGuestbook();
  }
}

async function initializeGuestbook() {
  try {
    const [{ createClient }, { supabaseConfig }] = await Promise.all([
      import("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm"),
      import("../loginsystem/config.js"),
    ]);
    connectGuestbook(createClient(supabaseConfig.url, supabaseConfig.publishableKey));
  } catch (error) {
    console.error("Guest book could not be initialized:", error);
    const status = document.querySelector("#guestbook-status");
    if (status) {
      status.textContent =
        "The guest book is unavailable. Please open the site from the project root and try again.";
    }
    const submitButton = document.querySelector("#guestbook-form [type='submit']");
    if (submitButton) submitButton.disabled = true;
    const entries = document.querySelector("#guestbook-entries");
    if (entries) {
      entries.innerHTML =
        '<p class="guestbook-error">Guest-book messages are unavailable until the site is served from the project root.</p>';
    }
  }
}

let coachSessionsClient = null;

async function initializeCoachSessions() {
  try {
    const [{ createClient }, { supabaseConfig }] = await Promise.all([
      import("https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm"),
      import("../loginsystem/config.js"),
    ]);
    coachSessionsClient = createClient(supabaseConfig.url, supabaseConfig.publishableKey);
    const addedPages = await loadCoachSessionPages(coachSessionsClient);
    if (addedPages.length && activeSectionId === "racketball") {
      elements.pageTabs.innerHTML = renderPageTabs(
        getActiveSection().pages,
        activePageId,
      );
      scrollActiveTabIntoView(elements.pageTabs);
    }
  } catch (error) {
    console.error("Coach sessions could not be loaded:", error);
  }
}

async function refreshCoachSessionTabs() {
  if (!coachSessionsClient) return;
  try {
    const addedPages = await loadCoachSessionPages(coachSessionsClient, { force: true });
    if (addedPages.length) {
      elements.pageTabs.innerHTML = renderPageTabs(
        getActiveSection().pages,
        activePageId,
      );
      scrollActiveTabIntoView(elements.pageTabs);
    }
  } catch (error) {
    console.error("Coach sessions could not be refreshed:", error);
  }
}

document.addEventListener("click", (event) => {
  const sectionButton = event.target.closest("[data-section-id]");
  const pageButton = event.target.closest("[data-page-id]");

  if (sectionButton) {
    activeSectionId = sectionButton.dataset.sectionId;
    activePageId = getActiveSection().pages[0].id;
    elements.pageTabs?.classList.remove("is-expanded");
    render();
    if (activeSectionId === "racketball") void refreshCoachSessionTabs();
  } else if (pageButton) {
    activePageId = pageButton.dataset.pageId;
    render();
  }
});

render();
void initializeCoachSessions();
