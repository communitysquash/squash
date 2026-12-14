import { escapeHtml } from "../shared/html.js";
import { createClient } from "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/+esm";
import { renderTitle } from "../Public/elements/title/title.js";
import { renderSectionTabs } from "../Public/elements/section/section.js";
import { renderPageTabs, scrollActiveTabIntoView } from "../Public/elements/tabs/tabs.js";
import { supabaseConfig } from "../loginsystem/config.js";
import { renderMemberAccount } from "./elements/account/account.js";
import { sections } from "./config.js";
import {
  connectMemberFriendsControls,
  connectGroupsControls,
  connectCommunityControls,
  connectMemberPointsControls,
  renderMemberPage,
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
  setActivePlayerProfile,
  setPlayerProfileActivityExpanded,
  setPlayerProfileShoutsExpanded,
} from "./pages/stats/stats.js";
import { connectStatsOverviewControls } from "./pages/stats/overview.js";
import { loadCoachSessionPages } from "../Public/coach-sessions.js";
import { connectPlayerProfileControls } from "./pages/stats/player-profile.js";

const elements = {
  title: document.querySelector("#site-title"),
  account: document.querySelector("#account-area"),
  sectionTabs: document.querySelector("#section-navigation"),
  pageTabs: document.querySelector("#page-navigation"),
  pageContent: document.querySelector("#page-content"),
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

async function loadMessageCentre() {
  const panel = document.querySelector("#message-centre-panel");
  const list = panel?.querySelector("#message-list");
  if (!panel || !list) return;

  try {
    const { data: friendsData } = await supabase.rpc("community_list_friends");
    const recipientSelect = panel.querySelector("select[name='recipient']");
    if (recipientSelect) {
      const friends = (friendsData?.friends || []).filter(
        (friend) => friend.friend_user_id && friend.profile_available,
      );
      recipientSelect.innerHTML =
        `<option value="">Choose a friend…</option>` +
        friends
          .map(
            (friend) =>
              `<option value="${escapeHtml(friend.friend_user_id)}">${escapeHtml(friend.friend_name)}</option>`,
          )
          .join("");
    }
  } catch {
    // Friends list is only for the compose dropdown; ignore failures.
  }

  try {
    const { data, error } = await supabase.rpc("community_list_my_messages", {
      limit_count: 20,
    });
    if (error) throw error;
    const messages = data || [];
    list.innerHTML = messages.length
      ? messages
          .map(
            (message) => `
              <article class="message-item${message.read_at ? "" : " is-unread"}">
                <header>
                  <strong>${escapeHtml(message.kind === "system" ? "System" : message.sender_name || "Member")} · ${escapeHtml(message.subject)}</strong>
                  <time>${escapeHtml(new Date(message.created_at).toLocaleString([], { dateStyle: "medium", timeStyle: "short" }))}</time>
                </header>
                <p>${escapeHtml(message.body)}</p>
                ${message.link_page ? `<button type="button" class="button button-outline" data-page-id="${escapeHtml(message.link_page)}">${escapeHtml(message.link_label || "Open")}</button>` : ""}
              </article>`,
          )
          .join("")
      : `<p class="member-note">No messages yet.</p>`;

    await supabase.rpc("community_mark_messages_read");
    refreshMessageBadge();
  } catch (error) {
    console.error("Messages load failed:", error.message);
    list.innerHTML = `<p class="member-error">Messages could not be loaded. Please check that migration 071 has been applied.</p>`;
  }
}

function connectMessageCentre() {
  const button = document.querySelector("#message-centre-button");
  const panel = document.querySelector("#message-centre-panel");
  if (!button || !panel) return;

  button.addEventListener("click", async () => {
    const opening = panel.hidden;
    panel.hidden = !opening;
    if (opening) {
      await loadMessageCentre();
    }
  });

  panel.querySelector("[data-message-close]")?.addEventListener("click", () => {
    panel.hidden = true;
  });

  panel.addEventListener("click", (event) => {
    if (event.target.closest("[data-page-id]")) {
      panel.hidden = true;
    }
  });

  const form = panel.querySelector("#message-compose-form");
  form?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const status = form.querySelector(".message-form-status");
    const submitButton = form.querySelector('[type="submit"]');
    const data = new FormData(form);
    submitButton.disabled = true;
    if (status) status.textContent = "";
    try {
      const { error } = await supabase.rpc("community_send_private_message", {
        recipient_user_id: String(data.get("recipient") || ""),
        message_subject: String(data.get("subject") || ""),
        message_body: String(data.get("body") || ""),
      });
      if (error) throw error;
      form.reset();
      if (status) status.textContent = "Message sent.";
      await loadMessageCentre();
    } catch (error) {
      console.error("Private message send failed:", error.message);
      if (status) {
        status.textContent = `Could not send: ${error.message}`;
        status.classList.add("member-error");
      }
    } finally {
      submitButton.disabled = false;
    }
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
  connectMessageCentre();
  refreshMessageBadge();
  elements.sectionTabs.innerHTML = renderSectionTabs(
    visibleSections,
    activeSectionId,
  );
  elements.pageTabs.innerHTML = renderPageTabs(
    visibleSections.find((section) => section.id === activeSectionId).pages,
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
  if (section.id === "racketball") {
    try {
      await loadCoachSessionPages(supabase, { force: true });
    } catch (error) {
      console.error("Coach sessions could not be refreshed:", error);
    }
  }
  elements.pageTabs.innerHTML = renderPageTabs(
    getVisiblePages(section),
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
  if (section.id === "members" && page.id === "friends") {
    connectMemberFriendsControls(supabase, async () => {
      await renderContent();
    });
  }
  if (section.id === "members" && page.id === "groups") {
    connectGroupsControls(supabase, async () => {
      await renderContent();
    });
  }
  if (section.id === "members" && page.id === "points") {
    connectMemberPointsControls(async () => {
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
              (!table?.dataset.teamCompetition ||
                row.dataset.competition === selectedTeamCompetition) &&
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

    let visibleRows = 0;
    rows.forEach((row) => {
      const visible =
        (!table?.dataset.teamCompetition ||
          row.dataset.competition === selectedTeamCompetition) &&
        (!club || row.dataset.club === club) &&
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
          : `There are no ${selectedTeamCompetition === "ladies" ? "Ladies" : "Main"} team results for these filters.`;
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
      if (teamPlayerCount) {
        const categoryCount = originalRows.filter(
          (row) => row.dataset.competition === selectedTeamCompetition,
        ).length;
        teamPlayerCount.textContent = `${categoryCount.toLocaleString()} players`;
      }
      applyFilters();
    });
  });
  seasonFilter?.addEventListener("change", applyFilters);
  clubFilter?.addEventListener("change", applyFilters);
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
}

document.addEventListener("click", async (event) => {
  const sectionButton = event.target.closest("[data-section-id]");
  const pageButton = event.target.closest("[data-page-id]");
  const communityPointsLink = event.target.closest("[data-community-points-link]");
  const logoutButton = event.target.closest("#logout-button");
  const playerProfileLink = event.target.closest("[data-player-profile-key]");
  const profileBackButton = event.target.closest(".profile-back");

  if (playerProfileLink) {
    event.preventDefault();
    setActivePlayerProfile(playerProfileLink.dataset.playerProfileKey);
    activeSectionId = "stats";
    activePageId = "leaderboard";
    activeStatsPageOverride = null;
    renderHeader();
    await renderContent();
    return;
  }

  if (profileBackButton) {
    setActivePlayerProfile(null);
    activeSectionId = "stats";
    activePageId = "leaderboard";
    activeStatsPageOverride = null;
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
    renderHeader();
    await renderContent();
  } else if (communityPointsLink) {
    event.preventDefault();
    activeSectionId = "stats";
    activeStatsPageOverride = "points";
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
    if (sectionChanged) renderHeader();
    await renderContent();
    const scrollTarget = pageButton.dataset.scrollTarget
      ? document.getElementById(pageButton.dataset.scrollTarget)
      : null;
    scrollTarget?.scrollIntoView({ behavior: "smooth", block: "start" });
  }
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

  renderHeader();
  await renderContent();

  supabase.auth.onAuthStateChange((event, session) => {
    if (event === "SIGNED_OUT" || !session?.user) {
      window.location.replace(publicPath);
    }
  });
}

startMemberSite();
