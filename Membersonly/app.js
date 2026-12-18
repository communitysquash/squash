import { escapeHtml } from "../shared/html.js";
import { createClient } from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";
import { renderTitle } from "../Public/elements/title/title.js";
import { renderSectionTabs } from "../Public/elements/section/section.js";
import { renderPageTabs, scrollActiveTabIntoView } from "../Public/elements/tabs/tabs.js";
import { supabaseConfig } from "../loginsystem/config.js";
import { renderMemberAccount } from "./elements/account/account.js";
import {
  connectFriendsDrawerButton,
  initFriendsDrawer,
  refreshFriendsBadges,
} from "./elements/friends-drawer.js";
import { sections } from "./config.js";
import {
  connectGroupsControls,
  getActiveGroupProfileId,
  setActiveGroupProfile,
  connectMessagesControls,
  connectCommunityControls,
  setActiveForumThread,
  connectMemberPointsControls,
  renderMemberPage,
  resetGroupEntered,
} from "./pages/page-content.js";
import {
  connectMemberAccountControls,
} from "./pages/members/account.js";
import {
  connectAdminControls,
  connectAvatarReviewControls,
  connectStatsPageControls,
} from "../Admin/admin.js";
import {
  connectSltcEnterResultsControls,
  connectSltcExportQueueControls,
  connectSltcScorecardControls,
  getActivePlayerProfileKey,
  setActivePlayerProfile,
  setPlayerProfileActivityExpanded,
  setPlayerProfileShoutsExpanded,
} from "./pages/stats/stats.js";
import { connectStatsOverviewControls } from "./pages/stats/overview.js";
import { setPendingMessageRecipient } from "./pages/members/messages.js";
import { loadCoachSessionPages } from "../Public/coach-sessions.js";
import { connectPlayerProfileControls } from "./pages/stats/player-profile.js";

const elements = {
  title: document.querySelector("#site-title"),
  account: document.querySelector("#account-area"),
  sectionTabs: document.querySelector("#section-navigation"),
  pageTabs: document.querySelector("#page-navigation"),
  pageContent: document.querySelector("#page-content"),
  platformStats: document.querySelector("#platform-stats"),
  platformRegistered: document.querySelector("#platform-registered-count"),
  platformOnlineCount: document.querySelector("#platform-online-count"),
  platformPeak: document.querySelector("#platform-peak-count"),
  platformOnlineButton: document.querySelector("#platform-online-button"),
  platformOnlinePanel: document.querySelector("#platform-online-panel"),
  platformRegisteredButton: document.querySelector(
    "#platform-registered-button",
  ),
  platformRegisteredPanel: document.querySelector(
    "#platform-registered-panel",
  ),
};

const loginPath = "../loginsystem/index.html?view=login";
const publicPath = "../Public/index.html";
let supabase;
let currentUser;
let currentProfile;
let activeSectionId = "members";
let activePageId = "my-account";
let activeStatsPageOverride = null;
let pendingStatsHighlightPlayerKey = null;
let pendingStatsHighlightSeason = null;
let pendingStatsHighlightAllTime = false;
let renderVersion = 0;

let lastPushedNavigationKey = null;

function navigationState() {
  return {
    sectionId: activeSectionId,
    pageId: activePageId,
    statsOverride: activeStatsPageOverride,
    playerKey: getActivePlayerProfileKey(),
    groupProfileId: getActiveGroupProfileId(),
  };
}

function pushNavigationState() {
  const state = navigationState();
  const key = JSON.stringify(state);
  if (key === lastPushedNavigationKey) return;
  lastPushedNavigationKey = key;
  window.history.pushState(state, "", window.location.href);
}

window.addEventListener("popstate", async (event) => {
  const state = event.state;
  if (state?.sectionId && state?.pageId) {
    activeSectionId = state.sectionId;
    activePageId = state.pageId;
    activeStatsPageOverride = state.statsOverride || null;
    setActivePlayerProfile(state.playerKey || null);
    setActiveGroupProfile(state.groupProfileId || null);
    lastPushedNavigationKey = JSON.stringify(navigationState());
  }
  renderHeader();
  await renderContent();
  window.scrollTo(0, 0);
});

function canAccessAdminPage(profile) {
  return (
    profile?.role === "admin" ||
    (profile?.tool_grants || []).length > 0
  );
}

async function loadCurrentToolGrants() {
  try {
    const { data, error } = await supabase.rpc("current_member_tool_grants");
    if (error) {
      console.error("Member tool grants could not be loaded:", error.message);
      return [];
    }
    return data || [];
  } catch (error) {
    console.error("Member tool grants could not be loaded:", error);
    return [];
  }
}

function getActiveSection() {
  return sections.find((section) => section.id === activeSectionId);
}

function getVisiblePages(section) {
  return section.pages.filter(
    (page) =>
      (!page.adminOnly || canAccessAdminPage(currentProfile)) &&
      (!page.linkedOnly ||
        Boolean(currentProfile?.player_key) ||
        currentProfile?.role === "admin"),
  );
}

function getActivePage() {
  return getVisiblePages(getActiveSection()).find((page) => page.id === activePageId);
}

function getTabPages(section) {
  return getVisiblePages(section).filter((page) => !page.tabHidden);
}



async function refreshMessageBadge() {
  const button = document.querySelector("#message-centre-button");
  const badge = document.querySelector("#message-unread-badge");
  if (!button || !badge) return;
  try {
    const { data, error } = await supabase.rpc("community_my_unread_count");
    if (error) throw error;
    const count = Number(data) || 0;
    badge.hidden = count === 0;
    badge.textContent = count > 99 ? "99+" : String(count);
    button.classList.toggle("has-unread", count > 0);
    button.setAttribute(
      "aria-label",
      count ? `Messages, ${count} unread` : "Open messages",
    );
  } catch {
    badge.hidden = true;
    button.classList.remove("has-unread");
  }
}

let platformPanelOpen = null;

function platformMemberRow(member, isOnline) {
  return `
    <li>
      <span class="friends-presence-dot${isOnline ? " is-online" : ""}" aria-hidden="true"></span>
      ${
        member.player_key
          ? `<button type="button" class="platform-online-name" data-player-profile-key="${escapeHtml(member.player_key)}">${escapeHtml(member.display_name || "Member")}</button>`
          : `<strong>${escapeHtml(member.display_name || "Member")}</strong>`
      }
      ${member.is_admin ? `<span class="platform-admin-flag">Admin</span>` : member.is_moderator ? `<span class="platform-admin-flag">Mod</span>` : ""}
    </li>`;
}

async function renderOnlineMembers() {
  const panel = elements.platformOnlinePanel;
  if (!panel) return;
  try {
    const { data, error } = await supabase.rpc(
      "community_list_online_members",
    );
    if (error) throw error;
    const members = data || [];
    panel.innerHTML = members.length
      ? `<ul class="platform-panel-list">${members.map((member) => platformMemberRow(member, true)).join("")}</ul>`
      : `<p class="member-note">No one is online right now.</p>`;
  } catch {
    panel.innerHTML = `<p class="member-note">Online list unavailable.</p>`;
  }
}

async function renderRegisteredMembers() {
  const panel = elements.platformRegisteredPanel;
  if (!panel) return;
  try {
    const { data, error } = await supabase.rpc(
      "community_list_registered_members",
    );
    if (error) throw error;
    const members = data || [];
    panel.innerHTML = members.length
      ? `<ul class="platform-panel-list">${members.map((member) => platformMemberRow(member, Boolean(member.online))).join("")}</ul>`
      : `<p class="member-note">No registered members yet.</p>`;
  } catch {
    panel.innerHTML = `<p class="member-note">Registered list unavailable.</p>`;
  }
}

function applyPlatformPanels() {
  const panels = {
    online: elements.platformOnlinePanel,
    registered: elements.platformRegisteredPanel,
  };
  const buttons = {
    online: elements.platformOnlineButton,
    registered: elements.platformRegisteredButton,
  };
  for (const key of ["online", "registered"]) {
    if (panels[key]) panels[key].hidden = platformPanelOpen !== key;
    if (buttons[key]) {
      buttons[key].setAttribute(
        "aria-expanded",
        String(platformPanelOpen === key),
      );
    }
  }
  if (platformPanelOpen) positionPlatformPanel(platformPanelOpen);
}

function positionPlatformPanel(which) {
  const panel =
    which === "registered"
      ? elements.platformRegisteredPanel
      : elements.platformOnlinePanel;
  const button =
    which === "registered"
      ? elements.platformRegisteredButton
      : elements.platformOnlineButton;
  if (!panel || !button || panel.hidden) return;
  const rect = button.getBoundingClientRect();
  const left = Math.max(
    8,
    Math.min(rect.left, window.innerWidth - panel.offsetWidth - 8),
  );
  panel.style.left = `${left}px`;
  panel.style.top = `${rect.bottom + 6}px`;
}

function setPlatformPanel(which) {
  platformPanelOpen = platformPanelOpen === which ? null : which;
  applyPlatformPanels();
  if (platformPanelOpen === "online") renderOnlineMembers();
  if (platformPanelOpen === "registered") renderRegisteredMembers();
}

function closePlatformPanels() {
  if (!platformPanelOpen) return;
  platformPanelOpen = null;
  applyPlatformPanels();
}

async function refreshPlatformStats() {
  if (!elements.platformStats) return;
  try {
    const { data, error } = await supabase.rpc("community_platform_stats");
    if (error) throw error;
    const stats = data?.[0];
    if (!stats) throw new Error("Platform stats unavailable");
    elements.platformStats.hidden = false;
    elements.platformRegistered.textContent = Number(
      stats.registered_count,
    ).toLocaleString();
    elements.platformOnlineCount.textContent = Number(
      stats.online_count,
    ).toLocaleString();
    elements.platformPeak.textContent = Number(
      stats.peak_all_time,
    ).toLocaleString();
    if (platformPanelOpen === "online") await renderOnlineMembers();
    if (platformPanelOpen === "registered") await renderRegisteredMembers();
  } catch {
    elements.platformStats.hidden = true;
  }
}

function connectPlatformStats() {
  const button = elements.platformOnlineButton;
  if (!button || button.dataset.connected) return;
  button.dataset.connected = "true";
  button.addEventListener("click", () => setPlatformPanel("online"));
  elements.platformRegisteredButton?.addEventListener("click", () =>
    setPlatformPanel("registered"),
  );
  document.addEventListener("click", (event) => {
    if (event.target.closest("[data-player-profile-key]")) {
      closePlatformPanels();
      return;
    }
    if (platformPanelOpen && !event.target.closest("#platform-stats")) {
      closePlatformPanels();
    }
  });
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape") closePlatformPanels();
  });
  const headerMain = document.querySelector(".header-main");
  window.addEventListener(
    "scroll",
    (event) => {
      if (!platformPanelOpen) return;
      if (event.target === headerMain) {
        positionPlatformPanel(platformPanelOpen);
      } else {
        closePlatformPanels();
      }
    },
    { passive: true, capture: true },
  );
  window.addEventListener("resize", () => {
    if (platformPanelOpen) positionPlatformPanel(platformPanelOpen);
  });
}

function renderHeader() {
  const visibleSections = sections
    .map((section) => ({ ...section, pages: getVisiblePages(section) }))
    .filter((section) => section.pages.length);
  elements.title.innerHTML = renderTitle(publicPath);
  const displayName =
    currentProfile?.display_name || currentUser.email?.split("@")[0] || "Member";
  elements.account.innerHTML = renderMemberAccount(displayName, currentProfile?.player_key);
  connectFriendsDrawerButton(supabase);
  refreshMessageBadge();
  elements.sectionTabs.innerHTML = renderSectionTabs(
    visibleSections,
    activeSectionId,
  );
  elements.pageTabs.innerHTML = renderPageTabs(
    getTabPages(visibleSections.find((section) => section.id === activeSectionId)),
    activePageId,
  );
  scrollActiveTabIntoView(elements.pageTabs);
}

async function renderContent() {
  const version = ++renderVersion;
  const section = getActiveSection();
  const navigationPage = getActivePage();
  const page =
    section.id === "stats" && activeStatsPageOverride === "points"
      ? { id: "points", label: "Community Points" }
      : navigationPage;
  if (!(section.id === "members" && navigationPage?.id === "group-profile")) {
    void resetGroupEntered(supabase);
  }
  if (section.id === "racketball") {
    try {
      await loadCoachSessionPages(supabase, { force: true });
    } catch (error) {
      console.error("Coach sessions could not be refreshed:", error);
    }
  }
  elements.pageTabs.innerHTML = renderPageTabs(
    getTabPages(section),
    navigationPage.id,
  );
  scrollActiveTabIntoView(elements.pageTabs);
  elements.pageContent.innerHTML =
    '<p class="member-loading" role="status">Loading this page…</p>';

  let content;
  try {
    content = currentProfile
      ? await renderMemberPage(section, page, supabase, currentUser, currentProfile)
      : `<section class="member-panel"><p class="member-error">Your member profile could not be loaded. Please try signing out and back in.</p></section>`;
  } catch (error) {
    console.error("Member page load failed:", error);
    content =
      '<section class="member-panel"><p class="member-error">This page could not be loaded. Please try again.</p></section>';
  }

  if (version !== renderVersion) return;
  elements.pageContent.innerHTML = content;
  if (section.id === "members" && page.id === "my-account" && currentProfile) {
    connectMemberAccountControls(supabase, currentUser);
  }
  if (
    section.id === "members" &&
    (page.id === "groups" ||
      page.id === "create-group" ||
      page.id === "group-profile")
  ) {
    connectGroupsControls(supabase, async () => {
      await renderContent();
    });
  }
  if (section.id === "members" && page.id === "messages") {
    connectMessagesControls(supabase, async () => {
      await renderContent();
    });
  }
  if (section.id === "members" && page.id === "points") {
    connectMemberPointsControls(supabase, async () => {
      await renderContent();
    });
  }
  if (section.id === "members" && page.id === "community" && currentProfile?.player_key) {
    connectCommunityControls(supabase, currentProfile, async () => {
      await renderContent();
    });
  }
  if (
    (section.id === "members" && page.id === "community") ||
    (section.id === "members" && page.id === "admin" && currentProfile?.role === "admin")
  ) {
    connectAvatarReviewControls(supabase, async () => {
      await renderContent();
    });
  }
  if (
    section.id === "stats" &&
    page.id === "leaderboard" &&
    document.querySelector("#player-profile-page")
  ) {
    connectPlayerProfileControls(
      supabase,
      async () => {
        await renderContent();
      },
      async (expanded) => {
        setPlayerProfileShoutsExpanded(expanded);
        await renderContent();
      },
      async (expanded) => {
        setPlayerProfileActivityExpanded(expanded);
        await renderContent();
      },
      async (keptPlayerKey) => {
        setActivePlayerProfile(keptPlayerKey);
        await renderContent();
      },
    );
  }
  if (section.id === "stats" && page.id === "stats-overview") {
    connectStatsOverviewControls(supabase);
  }
  if (section.id === "members" && page.id === "admin" && canAccessAdminPage(currentProfile)) {
    connectAdminControls(supabase, async () => {
      await renderContent();
    });
    if (currentProfile?.role === "admin") {
      connectStatsPageControls(supabase, async () => {
        await renderContent();
      });
    }
  }
  if (section.id === "stats" && page.id !== "stats-overview") {
    connectStatsFilters();
  }
  if (section.id === "stats" && page.id === "sltc-scorecards") {
    connectSltcScorecardControls(supabase, async () => {
      await renderContent();
    });
  }
  if (section.id === "stats" && page.id === "sltc-enter-results") {
    connectSltcEnterResultsControls(supabase);
  }
  if (section.id === "stats" && page.id === "sltc-export-queue") {
    connectSltcExportQueueControls(supabase, async () => {
      await renderContent();
    });
  }
  if (pendingStatsHighlightPlayerKey && section.id === "stats" && page.id !== "points") {
    const targetKey = pendingStatsHighlightPlayerKey;
    pendingStatsHighlightPlayerKey = null;
    pendingStatsHighlightSeason = null;
    pendingStatsHighlightAllTime = false;
    const targetRow = [...elements.pageContent.querySelectorAll("tr[data-player-key]")]
      .find((row) => row.dataset.playerKey === targetKey);
    if (targetRow && !targetRow.hidden) {
      targetRow.classList.add("stats-highlight-row");
      targetRow.scrollIntoView({ behavior: "smooth", block: "center" });
    }
  }
}

function connectStatsFilters() {
  const seasonFilter = document.querySelector("#stats-season-filter");
  const clubFilter = document.querySelector("#stats-club-filter");
  const personalisationFilter = document.querySelector("#stats-personalisation-filter");
  const playerFilter = document.querySelector("#stats-player-filter");
  const teamPlayerCount = document.querySelector("#teams-player-count");
  const teamCompetitionTabs = [
    ...document.querySelectorAll("[data-team-competition]"),
  ];
  const highlightAllTime = pendingStatsHighlightAllTime;
  pendingStatsHighlightAllTime = false;
  document.querySelectorAll("[data-sltc-season]").forEach((button) => {
    button.addEventListener("click", () => {
      const season = button.dataset.sltcSeason;
      document
        .querySelectorAll("[data-sltc-season]")
        .forEach((candidate) =>
          candidate.classList.toggle("is-active", candidate === button),
        );
      document
        .querySelectorAll("[data-sltc-team-season]")
        .forEach((row) => {
          row.hidden = row.dataset.sltcTeamSeason !== season;
        });
    });
  });

  if (!playerFilter) return;

  let cachedFriendKeys = null;
  const loadFriendKeys = async () => {
    if (cachedFriendKeys) return cachedFriendKeys;
    const { data, error } = await supabase.rpc("community_list_friends");
    if (error) {
      console.error("Friends filter load failed:", error.message);
      return new Set();
    }
    const friends = data?.friends || [];
    cachedFriendKeys = new Set(
      friends
        .filter((friend) => friend.profile_available && friend.player_key)
        .map((friend) => friend.player_key),
    );
    return cachedFriendKeys;
  };

  const table = document.querySelector("#competition-results-table");
  const sortButtons = [...document.querySelectorAll(".stats-sort-button")];
  const originalRows = table ? [...table.tBodies[0].rows] : [];
  let sortKey = table?.dataset.defaultSort || "";
  let sortDirection = table?.dataset.defaultDirection || "asc";
  let selectedTeamCompetition = table?.dataset.teamCompetition || "main";
  const matchesTeamCompetition = (row) =>
    !table?.dataset.teamCompetition ||
    (selectedTeamCompetition === "all"
      ? ["main", "ladies"].includes(row.dataset.competition)
      : row.dataset.competition === selectedTeamCompetition);
  const updateTeamPlayerCount = () => {
    if (!teamPlayerCount) return;
    const club = clubFilter?.value || "";
    const viewerClubs = (clubFilter?.dataset.viewerClubs || "")
      .split(",")
      .filter(Boolean);
    const count = originalRows.filter(
      (row) =>
        matchesTeamCompetition(row) &&
        (!club ||
          (club === "mine"
            ? viewerClubs.includes(row.dataset.club)
            : row.dataset.club === club)),
    ).length;
    teamPlayerCount.textContent = `${count.toLocaleString()} players`;
  };

  const sortRows = () => {
    if (!table || !sortKey) return;
    const body = table.tBodies[0];
    const header = table.querySelector(`[data-sort-column="${sortKey}"]`);
    const sortType =
      sortButtons
        .find((button) => button.dataset.sortKey === sortKey)
        ?.dataset.sortType || header?.dataset.sortType;
    const rows = [...body.rows];
    rows.sort((left, right) => {
      const leftValue = left.dataset[sortKey] || "";
      const rightValue = right.dataset[sortKey] || "";
      let comparison;
      if (sortType === "number") {
        comparison = Number(leftValue) - Number(rightValue);
      } else {
        comparison = leftValue.localeCompare(rightValue, undefined, {
          numeric: true,
          sensitivity: "base",
        });
      }

      if (comparison !== 0) {
        return sortDirection === "desc" ? -comparison : comparison;
      }
      if (sortKey !== "season") {
        const leftSeason = left.dataset.season || "";
        const rightSeason = right.dataset.season || "";
        if (leftSeason && rightSeason) {
          const seasonOrder = rightSeason.localeCompare(leftSeason);
          if (seasonOrder !== 0) return seasonOrder;
        }
      }
      return left.dataset.player.localeCompare(right.dataset.player);
    });
    rows.forEach((row) => body.append(row));

    table.querySelectorAll("[data-sort-column]").forEach((column) => {
      const active = column.dataset.sortColumn === sortKey;
      column.setAttribute(
        "aria-sort",
        active
          ? sortDirection === "desc"
            ? "descending"
            : "ascending"
          : "none",
      );
      const indicator = column.querySelector(".stats-sort-button span");
      if (indicator) {
        indicator.textContent = active
          ? sortDirection === "desc"
            ? " ↓"
            : " ↑"
          : "";
      }
    });
  };

  sortButtons.forEach((button) => {
    button.addEventListener("click", () => {
      if (button.dataset.sortKey === sortKey) {
        sortDirection = sortDirection === "asc" ? "desc" : "asc";
      } else {
        sortKey = button.dataset.sortKey;
        sortDirection = button.dataset.defaultDirection || "asc";
      }
      sortRows();
    });
  });

  if (sortButtons.length) sortRows();

  const applyFilters = async () => {
    const season = seasonFilter?.value || "";
    const club = clubFilter?.value || "";
    const personalisation = personalisationFilter?.value || "";
    const player = playerFilter.value.trim().toLowerCase();
    const friendKeys = personalisation === "friends" ? await loadFriendKeys() : null;
    const rankHeader = table?.querySelector('[data-sort-column="place"] .stats-sort-button');
    if (rankHeader && seasonFilter) {
      rankHeader.firstChild.textContent = season ? "Season rank" : "All-time rank";
    }
    if (table?.dataset.aggregateAllSeasons === "true") {
      const body = table.tBodies[0];
      if (highlightAllTime && seasonFilter) {
        seasonFilter.value = "";
      }
      let rowsToShow = originalRows.filter(
        (row) => !season || row.dataset.season === season,
      );

      if (!season) {
        const groupedRows = new Map();
        rowsToShow.forEach((row, index) => {
          const playerName = row.dataset.player;
          const groupKey =
            playerName === "anonymous player"
              ? `anonymous-${index}`
              : `player-${playerName}`;
          const grouped = groupedRows.get(groupKey);
          if (!grouped) {
            const aggregate = row.cloneNode(true);
            aggregate.dataset.season =
              playerName === "anonymous player" ? row.dataset.season : "All seasons";
            aggregate.cells[0].textContent = aggregate.dataset.season;
            groupedRows.set(groupKey, aggregate);
            return;
          }

          table.querySelectorAll("[data-sort-column]").forEach((column) => {
            const key = column.dataset.sortColumn;
            if (column.dataset.sortType !== "number" || key === "place") return;
            const total =
              Number(grouped.dataset[key] || 0) + Number(row.dataset[key] || 0);
            grouped.dataset[key] = String(total);
            const columnIndex = [...column.parentElement.children].indexOf(column);
            grouped.cells[columnIndex].textContent = String(total);
          });
        });

        rowsToShow = [...groupedRows.values()];
        const scoreColumn = table.querySelector('[data-sort-column="score"]');
        if (scoreColumn) {
          const scoreIndex = [...scoreColumn.parentElement.children].indexOf(scoreColumn);
          const hasAllTimeRanks = rowsToShow.every((row) => {
            const rank = Number(row.dataset.allTimeRank);
            return Number.isInteger(rank) && rank > 0;
          });
          const rankedRows = hasAllTimeRanks
            ? rowsToShow
            : rowsToShow.sort(
                (left, right) =>
                  Number(right.dataset.score || 0) -
                  Number(left.dataset.score || 0),
              );
          let previousScore = null;
          let rank = 0;
          rankedRows.forEach((row, index) => {
            const score = Number(row.dataset.score || 0);
            if (!hasAllTimeRanks && score !== previousScore) rank = index + 1;
            previousScore = score;
            const displayedRank = hasAllTimeRanks
              ? Number(row.dataset.allTimeRank)
              : rank;
            row.dataset.place = String(displayedRank);
            row.cells[1].textContent = String(displayedRank);
            row.cells[scoreIndex].textContent = String(score);
          });
        }
      }

      body.replaceChildren(...rowsToShow);
    }

    const rows = [...document.querySelectorAll("#competition-results-table tbody tr")];
    const placeHeader = table?.querySelector('[data-sort-column="place"]');
    const placeColumnIndex = placeHeader
      ? [...placeHeader.parentElement.children].indexOf(placeHeader)
      : -1;

    if (placeColumnIndex !== -1) {
      rows.forEach((row) => {
        if (table?.dataset.aggregateAllSeasons === "true" && !season) {
          row.dataset.originalPlace = row.dataset.place || "";
        } else if (row.dataset.originalPlace === undefined) {
          row.dataset.originalPlace = row.dataset.place || "";
        }
      });

      if (friendKeys) {
        const friendRows = rows
          .filter(
            (row) =>
              matchesTeamCompetition(row) &&
              (!season || row.dataset.season === season) &&
              row.dataset.playerKey &&
              friendKeys.has(row.dataset.playerKey),
          )
          .sort(
            (left, right) =>
              (Number(left.dataset.originalPlace) || 999999) -
                (Number(right.dataset.originalPlace) || 999999) ||
              (Number(right.dataset.score ?? right.dataset.points ?? 0) -
                Number(left.dataset.score ?? left.dataset.points ?? 0)),
          );
        let prevOrigPlace = null;
        let friendRank = 0;
        friendRows.forEach((row, index) => {
          const origPlace = Number(row.dataset.originalPlace) || 999999;
          if (origPlace !== prevOrigPlace) friendRank = index + 1;
          prevOrigPlace = origPlace;
          row.dataset.place = String(friendRank);
          row.cells[placeColumnIndex].textContent = String(friendRank);
        });
      } else {
        rows.forEach((row) => {
          const orig = row.dataset.originalPlace ?? "";
          row.dataset.place = orig;
          row.cells[placeColumnIndex].textContent = orig || "—";
        });
      }
    } else if (rows[0]?.dataset.seasonRank !== undefined) {
      if (friendKeys) {
        const friendRows = rows.filter(
          (row) =>
            (!season || row.dataset.season === season) &&
            row.dataset.playerKey &&
            friendKeys.has(row.dataset.playerKey),
        );
        const bySeason = new Map();
        friendRows.forEach((row) => {
          const key = row.dataset.season || "";
          if (!bySeason.has(key)) bySeason.set(key, []);
          bySeason.get(key).push(row);
        });
        bySeason.forEach((seasonRows) => {
          seasonRows.sort(
            (left, right) =>
              (Number(left.dataset.seasonRank) || 999999) -
              (Number(right.dataset.seasonRank) || 999999),
          );
          let prev = null;
          let rank = 0;
          seasonRows.forEach((row, index) => {
            const orig = Number(row.dataset.seasonRank) || 999999;
            if (orig !== prev) rank = index + 1;
            prev = orig;
            row.cells[1].textContent = String(rank);
          });
        });

        const allTimeByPlayer = new Map();
        friendRows.forEach((row) => {
          const key = row.dataset.playerKey;
          if (!allTimeByPlayer.has(key)) {
            allTimeByPlayer.set(key, Number(row.dataset.allTimeRank) || 999999);
          }
        });
        const sortedAllTimeKeys = [...allTimeByPlayer.entries()].sort(
          (left, right) => left[1] - right[1],
        );
        const allTimeRankMap = new Map();
        let prevAllTime = null;
        let allTimeRank = 0;
        sortedAllTimeKeys.forEach(([key, orig], index) => {
          if (orig !== prevAllTime) allTimeRank = index + 1;
          prevAllTime = orig;
          allTimeRankMap.set(key, allTimeRank);
        });
        friendRows.forEach((row) => {
          row.cells[2].textContent = String(
            allTimeRankMap.get(row.dataset.playerKey) ?? "—",
          );
        });
      } else {
        rows.forEach((row) => {
          row.cells[1].textContent = row.dataset.seasonRank || "—";
          row.cells[2].textContent = row.dataset.allTimeRank || "—";
        });
      }
    }

    const viewerClubs = (clubFilter?.dataset.viewerClubs || "")
      .split(",")
      .filter(Boolean);
    const matchesClub = (row) =>
      !club ||
      (club === "mine"
        ? viewerClubs.includes(row.dataset.club)
        : row.dataset.club === club);
    let visibleRows = 0;
    rows.forEach((row) => {
      const visible =
        matchesTeamCompetition(row) &&
        matchesClub(row) &&
        (!season || row.dataset.season === season) &&
        (!friendKeys || (row.dataset.playerKey && friendKeys.has(row.dataset.playerKey))) &&
        (!player || row.dataset.player.includes(player));
      row.hidden = !visible;
      if (visible) visibleRows += 1;
    });
    const emptyMessage = document.querySelector("#stats-filter-empty");
    if (emptyMessage) {
      emptyMessage.hidden = visibleRows !== 0;
      if (visibleRows === 0 && personalisation === "friends") {
        emptyMessage.textContent = "None of your friends have results for these filters.";
      } else if (visibleRows === 0 && table?.dataset.teamCompetition) {
        emptyMessage.textContent = selectedTeamCompetition === "racketball"
          ? "Racketball results are not available yet."
          : `There are no ${selectedTeamCompetition === "ladies" ? "Ladies" : selectedTeamCompetition === "all" ? "Main or Ladies" : "Main"} team results for these filters.`;
      } else {
        emptyMessage.textContent = "No results match these filters.";
      }
    }
    sortRows();
  };

  teamCompetitionTabs.forEach((tab) => {
    tab.addEventListener("click", () => {
      selectedTeamCompetition = tab.dataset.teamCompetition;
      if (table) table.dataset.teamCompetition = selectedTeamCompetition;
      teamCompetitionTabs.forEach((item) => {
        item.setAttribute(
          "aria-selected",
          String(item === tab),
        );
      });
      updateTeamPlayerCount();
      applyFilters();
    });
  });
  seasonFilter?.addEventListener("change", applyFilters);
  clubFilter?.addEventListener("change", () => {
    updateTeamPlayerCount();
    applyFilters();
  });
  personalisationFilter?.addEventListener("change", applyFilters);
  playerFilter.addEventListener("input", applyFilters);
  if (
    pendingStatsHighlightSeason &&
    seasonFilter &&
    [...seasonFilter.options].some(
      (option) => option.value === pendingStatsHighlightSeason,
    )
  ) {
    seasonFilter.value = pendingStatsHighlightSeason;
  }
  applyFilters();
  updateTeamPlayerCount();
}

document.addEventListener("click", async (event) => {
  const sectionButton = event.target.closest("[data-section-id]");
  const pageButton = event.target.closest("[data-page-id]");
  const communityPointsLink = event.target.closest("[data-community-points-link]");
  const logoutButton = event.target.closest("#logout-button");
  const groupForumLink = event.target.closest("[data-group-forum-group]");
  const groupProfileLink = event.target.closest("[data-group-profile-open]");
  const playerProfileLink = event.target.closest("[data-player-profile-key]");
  const privateMessageButton = event.target.closest("[data-private-message-player]");
  if (privateMessageButton) {
    setPendingMessageRecipient(
      `player:${privateMessageButton.dataset.privateMessagePlayer}`,
      privateMessageButton.dataset.privateMessageName,
    );
  }
  const profileBackButton = event.target.closest(".profile-back");

  if (groupForumLink) {
    event.preventDefault();
    setActiveForumThread(
      groupForumLink.dataset.groupForumGroup || null,
      groupForumLink.dataset.groupForumTopic || null,
    );
    setActivePlayerProfile(null);
    setActiveGroupProfile(null);
    activeSectionId = "members";
    activePageId = "community";
    activeStatsPageOverride = null;
    pushNavigationState();
    renderHeader();
    await renderContent();
    window.scrollTo(0, 0);
    return;
  }

  if (groupProfileLink) {
    event.preventDefault();
    setActiveGroupProfile(groupProfileLink.dataset.groupProfileOpen);
    setActivePlayerProfile(null);
    activeSectionId = "members";
    activePageId = "group-profile";
    activeStatsPageOverride = null;
    pushNavigationState();
    renderHeader();
    await renderContent();
    window.scrollTo(0, 0);
    return;
  }

  if (playerProfileLink) {
    event.preventDefault();
    setActivePlayerProfile(playerProfileLink.dataset.playerProfileKey);
    activeSectionId = "stats";
    activePageId = "leaderboard";
    activeStatsPageOverride = null;
    pushNavigationState();
    renderHeader();
    await renderContent();
    return;
  }

  if (profileBackButton) {
    setActivePlayerProfile(null);
    activeSectionId = "stats";
    activePageId = "leaderboard";
    activeStatsPageOverride = null;
    pushNavigationState();
    renderHeader();
    await renderContent();
    return;
  }

  if (logoutButton) {
    logoutButton.disabled = true;
    const { error } = await supabase.auth.signOut();
    if (error) {
      logoutButton.disabled = false;
      console.error("Sign out failed:", error.message);
      return;
    }
    window.location.replace(publicPath);
    return;
  }

  if (sectionButton) {
    const section = sections.find(
      (item) => item.id === sectionButton.dataset.sectionId,
    );
    if (!section) return;
    setActivePlayerProfile(null);
    activeSectionId = section.id;
    activePageId = getVisiblePages(section)[0].id;
    activeStatsPageOverride = null;
    elements.pageTabs?.classList.remove("is-expanded");
    pushNavigationState();
    renderHeader();
    await renderContent();
  } else if (communityPointsLink) {
    event.preventDefault();
    activeSectionId = "stats";
    activeStatsPageOverride = "points";
    pushNavigationState();
    await renderContent();
  } else if (pageButton) {
    let pageSection = getActiveSection();
    let page = getVisiblePages(pageSection).find(
      (item) => item.id === pageButton.dataset.pageId,
    );
    if (!page) {
      for (const section of sections) {
        const found = getVisiblePages(section).find(
          (item) => item.id === pageButton.dataset.pageId,
        );
        if (found) {
          pageSection = section;
          page = found;
          break;
        }
      }
    }
    if (
      !page ||
      (page.adminOnly && !canAccessAdminPage(currentProfile)) ||
      (page.linkedOnly &&
        !currentProfile?.player_key &&
        currentProfile?.role !== "admin")
    ) return;
    event.preventDefault();
    const sectionChanged = pageSection.id !== activeSectionId;
    setActivePlayerProfile(null);
    activeSectionId = pageSection.id;
    activePageId = page.id;
    activeStatsPageOverride = null;
    pendingStatsHighlightPlayerKey =
      pageButton.dataset.highlightPlayerKey || null;
    pendingStatsHighlightSeason =
      pageButton.dataset.highlightSeason || null;
    pendingStatsHighlightAllTime =
      pageButton.dataset.highlightAllTime === "true";
    pushNavigationState();
    if (sectionChanged) renderHeader();
    await renderContent();
    const scrollTarget = pageButton.dataset.scrollTarget
      ? document.getElementById(pageButton.dataset.scrollTarget)
      : null;
    scrollTarget?.scrollIntoView({ behavior: "smooth", block: "start" });
  }
});

// Double-click guard: ignore a second submission of the same
// form within 1.2s (flaky mice can double-record results).
document.addEventListener(
  "submit",
  (event) => {
    const form = event.target;
    if (!(form instanceof HTMLFormElement)) return;
    const now = Date.now();
    const last = Number(form.dataset.lastSubmitAt || 0);
    if (last && now - last < 1200) {
      event.preventDefault();
      event.stopImmediatePropagation();
      return;
    }
    form.dataset.lastSubmitAt = String(now);
  },
  true,
);

window.addEventListener("messages-read", () => {
  refreshMessageBadge();
});

window.addEventListener("member-profile-updated", async () => {
  const { data, error } = await supabase
    .from("member_profiles")
    .select("display_name, share_competition_stats, player_key, role")
    .eq("user_id", currentUser.id)
    .single();
  if (error) {
    console.error("Updated member profile load failed:", error.message);
    return;
  }
  currentProfile = data;
  currentProfile.tool_grants = await loadCurrentToolGrants();
  if (activePageId === "admin" && !canAccessAdminPage(currentProfile)) {
    activePageId = "my-account";
  }
  if (activePageId === "community" && !currentProfile.player_key) {
    activePageId = "my-account";
  }
  renderHeader();
  await renderContent();
});

async function sendPresenceHeartbeat() {
  if (!supabase || document.visibilityState === "hidden") return;
  try {
    await supabase.rpc("community_heartbeat");
  } catch {
    // Presence is best-effort (e.g. before migration 075 is applied).
  }
}

let presenceTimer = null;
let badgeTimer = null;

function startBadgeRefresh() {
  if (badgeTimer) return;
  const refresh = () => {
    refreshMessageBadge();
    refreshFriendsBadges(supabase);
    refreshPlatformStats();
  };
  refresh();
  badgeTimer = setInterval(refresh, 15000);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") refresh();
  });
  window.addEventListener("focus", refresh);
}

function startPresenceHeartbeat() {
  if (presenceTimer) return;
  sendPresenceHeartbeat();
  presenceTimer = setInterval(sendPresenceHeartbeat, 2 * 60 * 1000);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") {
      sendPresenceHeartbeat();
    }
  });
}

async function startMemberSite() {
  if (!supabaseConfig.publishableKey.trim()) {
    window.location.replace(loginPath);
    return;
  }

  supabase = createClient(supabaseConfig.url, supabaseConfig.publishableKey);
  const { data, error } = await supabase.auth.getSession();
  if (error) {
    console.error("Member session check failed:", error.message);
    window.location.replace(loginPath);
    return;
  }
  if (!data.session?.user) {
    window.location.replace(loginPath);
    return;
  }

  currentUser = data.session.user;
  const { data: profile, error: profileError } = await supabase
    .from("member_profiles")
    .select("display_name, share_competition_stats, player_key, role")
    .eq("user_id", currentUser.id)
    .single();

  if (profileError) {
    console.error("Member profile load failed:", profileError.message);
    currentProfile = null;
  } else {
    currentProfile = profile;
    currentProfile.tool_grants = await loadCurrentToolGrants();
  }

  try {
    await loadCoachSessionPages(supabase);
  } catch (error) {
    console.error("Coach sessions could not be loaded:", error);
  }

  window.history.replaceState(navigationState(), "", window.location.href);
  lastPushedNavigationKey = JSON.stringify(navigationState());
  renderHeader();
  initFriendsDrawer(supabase, currentUser.id);
  startPresenceHeartbeat();
  connectPlatformStats();
  startBadgeRefresh();
  await renderContent();

  supabase.auth.onAuthStateChange((event, session) => {
    if (event === "SIGNED_OUT" || !session?.user) {
      window.location.replace(publicPath);
    }
  });
}

startMemberSite();
