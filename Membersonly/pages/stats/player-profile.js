import { getAvatarUrl } from "../members/avatars.js";
import { competitionPointsLabel } from "../competition-points.js";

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

function formatPoints(value) {
  const points = Number(value ?? 0);
  return Number.isFinite(points) ? points.toLocaleString() : "0";
}

function ordinal(value) {
  const place = Number(value);
  if (!Number.isInteger(place) || place < 1) return "";
  const suffix =
    place % 100 >= 11 && place % 100 <= 13
      ? "th"
      : ({ 1: "st", 2: "nd", 3: "rd" }[place % 10] || "th");
  return `${place}${suffix}`;
}

function formatTeamMatch(match) {
  const date = new Date(`${match.played_on}T00:00:00`);
  const dateLabel = Number.isNaN(date.getTime())
    ? String(match.played_on || "Date unavailable")
    : date.toLocaleDateString([], { dateStyle: "medium" });
  const division = match.division_name || (
    match.division_number ? `Division ${match.division_number}` : "Division unavailable"
  );
  const gameScore =
    match.games_won !== null && match.games_won !== undefined &&
    match.games_lost !== null && match.games_lost !== undefined
      ? ` · ${formatPoints(match.games_won)}–${formatPoints(match.games_lost)}`
      : "";
  const result = match.result ? `${match.result}${gameScore}` : "Result pending";
  return `${dateLabel} · ${match.team_name || `Team ${match.team_number}`} vs ${match.opponent_team_name || "opponents"} · ${match.opponent_name || "Opponent unavailable"} · ${division} · String ${formatPoints(match.string_position)} · ${result}`;
}

const competitionPages = {
  peteroberts: { label: "Wednesday Handicap", page: "wednesday-handicap" },
  juniorclubnight: { label: "Junior Handicap", page: "junior-handicap" },
  boxleagues: { label: "Box Leagues", page: "box-leagues" },
  generationcup: { label: "Generation Cup", page: "generation-cup" },
  racketballclubnight: { label: "Racketball Handicap", page: "racketball-handicap" },
  sltc: {
    label: "Squash Levels Team Challenge",
    page: "squash-levels-team-challenge",
  },
};

function renderCompetitionProgress(event, subject, playerKey) {
  if (event.competition === "teams" && Array.isArray(event.team_matches)) {
    return `
      <div class="profile-feed-competition">
        <strong class="profile-feed-event-label">Team match results · ${escapeHtml(event.season || "Season")}</strong>
        <ul class="profile-feed-team-matches">
          ${event.team_matches.map((match) => `<li>${escapeHtml(formatTeamMatch(match))}</li>`).join("")}
        </ul>
      </div>
    `;
  }
  const page = competitionPages[event.competition] || {
    label: event.competition || "Competition",
    page: "",
  };
  const competitionLabel = page.page
    ? `<a href="#page-${escapeHtml(page.page)}" data-page-id="${escapeHtml(page.page)}" data-highlight-player-key="${escapeHtml(playerKey || "")}" data-highlight-season="${escapeHtml(event.season || "")}">${escapeHtml(page.label)}</a>`
    : escapeHtml(page.label);
  const hasDetailedCompetitionPoints =
    event.competition_points_gained !== null &&
    event.competition_points_gained !== undefined;
  const pointsGained = Number(
    hasDetailedCompetitionPoints
      ? event.competition_points_gained
      : event.points_gained,
  );
  const hasPointsGained = Number.isFinite(pointsGained) && pointsGained > 0;
  const pointsLabel = competitionPointsLabel(event.competition);
  const previousRank = Number(event.previous_rank);
  const newRank = Number(event.new_rank);
  const movedUpThisSeason =
    Number.isInteger(previousRank) &&
    Number.isInteger(newRank) &&
    newRank > 0 &&
    newRank < previousRank &&
    hasPointsGained;
  const previousAllTimeRank = Number(event.all_time_previous_rank);
  const newAllTimeRank = Number(event.all_time_new_rank);
  const movedUpAllTime =
    Number.isInteger(previousAllTimeRank) &&
    Number.isInteger(newAllTimeRank) &&
    newAllTimeRank > 0 &&
    newAllTimeRank < previousAllTimeRank &&
    hasPointsGained;
  const allTimeStandingsLabel = page.page
    ? `<a href="#page-${escapeHtml(page.page)}" data-page-id="${escapeHtml(page.page)}" data-highlight-player-key="${escapeHtml(playerKey || "")}" data-highlight-all-time="true">all-time standings</a>`
    : "all-time standings";
  const season = event.season
    ? ` <span class="profile-feed-season">· ${escapeHtml(event.season)} season</span>`
    : "";
  if (!hasPointsGained && !movedUpThisSeason && !movedUpAllTime) return "";

  return `
    <div class="profile-feed-competition">
      <strong class="profile-feed-event-label">${competitionLabel}${season}</strong>
      ${hasPointsGained
        ? `<p>${subject} earned <strong>+${formatPoints(pointsGained)} ${pointsLabel}</strong>.</p>`
        : ""}
      ${movedUpThisSeason
        ? `<p>${subject} climbed the ${escapeHtml(event.season || "current")} season standings from ${ordinal(previousRank)} to ${ordinal(newRank)}.</p>`
        : ""}
      ${movedUpAllTime
        ? `<p>${subject} climbed the ${allTimeStandingsLabel} from ${ordinal(previousAllTimeRank)} to ${ordinal(newAllTimeRank)}.</p>`
        : ""}
    </div>
  `;
}

function renderProfileActivity(activity, showAllHistory, isOwnProfile, playerName, playerKey) {
  const subject = isOwnProfile ? "You" : escapeHtml(playerName);
  const possessiveSubject = isOwnProfile ? "your" : `${escapeHtml(playerName)}’s`;
  if (!activity.length) {
    return `<p class="member-copy">${possessiveSubject} feed will show competition results and progress after new stats are imported.</p>`;
  }
  return `
    <ol class="profile-activity-list">
      ${activity.map((item) => {
        const competitions = Array.isArray(item.changed_competitions)
          ? item.changed_competitions
          : [];
        const competitionProgress = competitions
          .map((event) => renderCompetitionProgress(event, subject, playerKey))
          .filter(Boolean)
          .join("");
        const pointsGained = Number(item.points_gained);
        const gainedCommunityPoints = Number.isFinite(pointsGained) && pointsGained > 0;
        const previousRank = Number(item.previous_rank);
        const newRank = Number(item.new_rank);
        const climbedCommunityRank =
          gainedCommunityPoints &&
          Number.isInteger(previousRank) &&
          Number.isInteger(newRank) &&
          newRank > 0 &&
          newRank < previousRank;
        const leveledUp = item.previous_level !== null &&
          item.new_level !== null &&
          Number(item.new_level) > Number(item.previous_level);
        const date = new Date(item.created_at);
        const dateLabel = Number.isNaN(date.getTime())
          ? "Date unavailable"
          : date.toLocaleDateString([], { dateStyle: "long" });
        return `
          <li class="profile-activity-item${leveledUp ? " profile-activity-item-level-up" : ""}">
            <div class="profile-activity-mark" aria-hidden="true">${leveledUp ? "★" : "↗"}</div>
            <div class="profile-activity-content">
              <time class="profile-feed-date" datetime="${escapeHtml(item.created_at)}">${escapeHtml(dateLabel)}</time>
              ${competitionProgress}
              ${gainedCommunityPoints
                  ? `<p class="profile-feed-community-points">${subject} earned <strong>+${formatPoints(pointsGained)} <a href="#page-points" data-page-id="points" data-community-points-link>Community Points</a></strong>.</p>`
                : ""}
              ${climbedCommunityRank
                  ? `<p class="profile-feed-community-rank">${isOwnProfile ? "You are" : `${escapeHtml(playerName)} is`} now ranked <a href="#page-leaderboard" data-page-id="leaderboard" data-highlight-player-key="${escapeHtml(playerKey || "")}">${ordinal(newRank)}</a> in the Community Points leaderboard (up from ${ordinal(previousRank)}).</p>`
                : ""}
              ${leveledUp
                ? `<div class="profile-feed-level-up"><span>${isOwnProfile ? "Congratulations!" : `Level-up achievement for ${escapeHtml(playerName)}`}</span><strong>${isOwnProfile ? "You are" : `${escapeHtml(playerName)} is`} now Level ${formatPoints(item.new_level)}</strong></div>`
                : ""}
              ${!competitionProgress && !gainedCommunityPoints && !climbedCommunityRank && !leveledUp
                ? `<p class="profile-feed-generic">${possessiveSubject} competition progress was updated.</p>`
                : ""}
            </div>
          </li>
        `;
      }).join("")}
    </ol>
    <button class="button button-outline profile-activity-history" type="button" data-show-all="${showAllHistory}">
      ${showAllHistory ? "Show recent updates" : "View full history"}
    </button>
  `;
}

async function renderShout(supabase, shout, canDelete) {
  const avatarUrl = shout.author_avatar_path
    ? await getAvatarUrl(supabase, shout.author_avatar_path)
    : null;
  const initials = String(shout.author_name || "?")
    .trim()
    .split(/\s+/)
    .slice(0, 2)
    .map((part) => part[0] || "")
    .join("")
    .toUpperCase();
  const date = new Date(shout.created_at);
  const dateLabel = Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
  return `
    <article class="profile-shout">
      <div class="profile-shout-avatar">
        ${avatarUrl ? `<img src="${escapeHtml(avatarUrl)}" alt="" />` : `<span aria-hidden="true">${escapeHtml(initials)}</span>`}
      </div>
      <div class="profile-shout-content">
        <header><strong>${escapeHtml(shout.author_name)}</strong><time datetime="${escapeHtml(shout.created_at)}">${escapeHtml(dateLabel)}</time></header>
        <p>${escapeHtml(shout.body).replace(/\r?\n/g, "<br>")}</p>
      </div>
      ${canDelete ? `<button class="button button-outline profile-shout-delete" type="button" data-shout-id="${escapeHtml(shout.shout_id)}" aria-label="Delete message by ${escapeHtml(shout.author_name)}">Delete</button>` : ""}
    </article>
  `;
}

export async function renderPlayerProfile(
  supabase,
  playerKey,
  showAllShouts = false,
  showAllActivity = false,
) {
  const [profileResult, activityResult] = await Promise.all([
    supabase.rpc("community_player_profile", {
      target_player_key: playerKey,
      include_all_shouts: showAllShouts,
    }),
    supabase.rpc("community_player_activity", {
      target_player_key: playerKey,
      include_all_history: showAllActivity,
    }),
  ]);
  if (profileResult.error || activityResult.error) {
    console.error(
      "Player profile load failed:",
      profileResult.error?.message || activityResult.error?.message,
    );
    return `
      <section id="player-profile-page" class="member-page">
        <button class="button button-outline profile-back" type="button">← Back to stats</button>
        <section class="member-panel"><p class="member-error">This player profile or its progress history could not be loaded. Check that the latest social profile and stats activity database update has been applied.</p></section>
      </section>
    `;
  }

  const profile = profileResult.data?.[0];
  if (!profile) {
    return `
      <section id="player-profile-page" class="member-page">
        <button class="button button-outline profile-back" type="button">← Back to stats</button>
        <section class="member-panel"><p class="member-error">This player profile is not available.</p></section>
      </section>
    `;
  }

  const avatarUrl = profile.approved_avatar_path
    ? await getAvatarUrl(supabase, profile.approved_avatar_path)
    : null;
  const shouts = await Promise.all(
    (profile.shouts || []).map((shout) =>
      renderShout(supabase, shout, profile.viewer_is_admin),
    ),
  );
  const activity = activityResult.data || [];
  const isOwnPlayerProfile = profile.player_key === profile.viewer_player_key;
  const viewerFriendLimit = profile.viewer_is_admin
    ? "unlimited"
    : profile.viewer_friend_limit;
  const profileFriendLimit = profile.member_role === "Administrator"
    ? "unlimited"
    : profile.friend_limit;
  const friendControl = profile.is_friend
    ? `<button class="button button-outline profile-friend-remove" type="button" data-player-key="${escapeHtml(profile.player_key)}">Remove friend</button>`
    : profile.can_add_friend || profile.viewer_is_admin
      ? `<button class="button button-primary profile-friend-add" type="button" data-player-key="${escapeHtml(profile.player_key)}">Add friend</button>`
      : !isOwnPlayerProfile
        ? `<p class="member-note">${!profile.viewer_can_add_friend ? "Adding friends requires a linked player profile and level 1." : `Friends list full (${escapeHtml(profile.viewer_friends_used)}/${escapeHtml(viewerFriendLimit)}). Your limit is your level × 2 + 5.`}</p>`
        : "";
  const shoutForm = profile.can_shout
    ? `
      <form class="profile-shout-form account-form">
        <label><span>Leave a message (up to 500 characters)</span><textarea name="body" rows="3" maxlength="500" required></textarea></label>
        <button class="button button-primary" type="submit" data-player-key="${escapeHtml(profile.player_key)}">Post message</button>
        <p class="account-form-status member-note" role="status" aria-live="polite"></p>
      </form>
    `
    : !isOwnPlayerProfile
      ? '<p class="member-note profile-shout-gate">Leaving profile messages requires a linked player profile at level 3.</p>'
      : "";

  return `
    <section id="player-profile-page" class="member-page player-profile-page" aria-labelledby="player-profile-title">
      <button class="button button-outline profile-back" type="button">← Back to stats</button>
      <header class="player-profile-hero member-panel">
        <div class="player-profile-avatar">
          ${avatarUrl ? `<img src="${escapeHtml(avatarUrl)}" alt="${escapeHtml(profile.player_name)}'s approved avatar" />` : '<span aria-label="No avatar uploaded">?</span>'}
        </div>
        <div class="player-profile-identity">
          <p class="member-eyebrow">PLAYER PROFILE</p>
          <h1 id="player-profile-title">${escapeHtml(profile.player_name)}</h1>
          <p class="member-copy">${escapeHtml(profile.member_role || "Competition player")}</p>
        </div>
        <div class="player-profile-stats">
          <div><span>LEVEL</span><strong>${escapeHtml(profile.member_level)}</strong></div>
          <div><span>COMMUNITY POINTS</span><strong>${formatPoints(profile.total_points)}</strong></div>
          ${profile.player_rank === null || profile.player_rank === undefined ? "" : `<div><span>COMMUNITY RANK</span><strong>#${escapeHtml(profile.player_rank)}</strong></div>`}
          ${profile.is_member ? `<div><span>FRIENDS</span><strong>${escapeHtml(profile.friend_count)} / ${escapeHtml(profileFriendLimit)}</strong></div>` : ""}
        </div>
        ${friendControl ? `<div class="player-profile-friend-action">${friendControl}</div>` : ""}
      </header>

      <section class="member-panel profile-activity-panel" aria-labelledby="profile-activity-title">
        <div class="member-kicker">RECENT ACHIEVEMENTS</div>
        <h2 id="profile-activity-title">Player Feed</h2>
        <p class="member-copy">Competition points, Community Points, rank improvements and level-ups recorded when stats are updated.</p>
        ${renderProfileActivity(activity, showAllActivity, isOwnPlayerProfile, profile.player_name, profile.player_key)}
      </section>

      <section class="member-panel profile-shoutbox" aria-labelledby="profile-shoutbox-title">
        <div class="member-kicker">COMMUNITY</div>
        <div class="profile-shoutbox-heading">
          <div>
            <h2 id="profile-shoutbox-title">Shout box</h2>
            <p class="member-copy">${formatPoints(profile.shout_count)} message${Number(profile.shout_count) === 1 ? "" : "s"}</p>
          </div>
          ${Number(profile.shout_count) > 5 && !showAllShouts ? '<button class="button button-outline profile-shout-history" type="button">View all messages</button>' : showAllShouts && Number(profile.shout_count) > 5 ? '<button class="button button-outline profile-shout-recent" type="button">Show latest 5</button>' : ""}
        </div>
        ${shouts.length ? `<div class="profile-shout-list">${shouts.join("")}</div>` : '<p class="member-copy">No messages yet.</p>'}
        ${shoutForm}
        <p id="profile-action-status" class="member-note" role="status" aria-live="polite"></p>
      </section>
    </section>
  `;
}

export function connectPlayerProfileControls(
  supabase,
  onChange,
  onHistoryChange,
  onActivityHistoryChange,
) {
  const page = document.querySelector("#player-profile-page");
  if (!page) return;

  const setStatus = (form, message, isError = false) => {
    const status = form?.querySelector(".account-form-status") ||
      page.querySelector("#profile-action-status");
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };

  page.addEventListener("click", async (event) => {
    const retryButton = event.target.closest(".profile-shout-email-retry");
    if (retryButton) {
      retryButton.disabled = true;
      let error;
      try {
        ({ error } = await supabase.functions.invoke(
          "community-shout-notification",
          { body: { shout_id: retryButton.dataset.shoutId } },
        ));
      } catch (requestError) {
        error = requestError;
      }
      await onChange();
      const status = document.querySelector("#profile-action-status");
      if (status) {
        status.textContent = error
          ? "Your message remains posted, but its email notification could not be sent. Please contact the site administrator."
          : "The email notification was sent.";
        status.classList.toggle("member-error", Boolean(error));
      }
      if (error) console.error("Shout email notification retry failed:", error);
      return;
    }
    if (event.target.closest(".profile-shout-history")) {
      await onHistoryChange(true);
      return;
    }
    if (event.target.closest(".profile-shout-recent")) {
      await onHistoryChange(false);
      return;
    }
    const activityHistoryButton = event.target.closest(".profile-activity-history");
    if (activityHistoryButton) {
      await onActivityHistoryChange(activityHistoryButton.dataset.showAll !== "true");
      return;
    }
    const deleteButton = event.target.closest(".profile-shout-delete");
    if (deleteButton) {
      deleteButton.disabled = true;
      let error;
      try {
        ({ error } = await supabase.rpc("admin_delete_profile_shout", {
          target_shout_id: deleteButton.dataset.shoutId,
        }));
      } catch (requestError) {
        console.error("Profile shout deletion failed:", requestError);
        setStatus(null, "Message could not be deleted. Check your connection and try again.", true);
        deleteButton.disabled = false;
        return;
      }
      if (error) {
        console.error("Profile shout deletion failed:", error.message);
        setStatus(null, `Message could not be deleted: ${error.message}`, true);
        deleteButton.disabled = false;
        return;
      }
      await onChange();
      return;
    }
    const addButton = event.target.closest(".profile-friend-add");
    const removeButton = event.target.closest(".profile-friend-remove");
    if (!addButton && !removeButton) return;
    const button = addButton || removeButton;
    button.disabled = true;
    let result;
    try {
      result = addButton
        ? await supabase.rpc("community_add_friend", {
            target_player_key: addButton.dataset.playerKey,
          })
        : await supabase.rpc("community_remove_friend_by_player_key", {
            target_player_key: removeButton.dataset.playerKey,
          });
    } catch (requestError) {
      console.error("Friend list update failed:", requestError);
      setStatus(null, "Friend list could not be updated. Check your connection and try again.", true);
      button.disabled = false;
      return;
    }
    if (result.error) {
      console.error("Friend list update failed:", result.error.message);
      setStatus(null, `Friend list could not be updated: ${result.error.message}`, true);
      button.disabled = false;
      return;
    }
    await onChange();
  });

  page.addEventListener("submit", async (event) => {
    const form = event.target.closest(".profile-shout-form");
    if (!form) return;
    event.preventDefault();
    const button = form.querySelector('[type="submit"]');
    const body = new FormData(form).get("body");
    button.disabled = true;
    let error;
    let shoutId;
    try {
      ({ data: shoutId, error } = await supabase.rpc("community_add_profile_shout", {
        target_player_key: button.dataset.playerKey,
        shout_body: body,
      }));
    } catch (requestError) {
      console.error("Profile shout failed:", requestError);
      setStatus(form, "Message could not be posted. Check your connection and try again.", true);
      button.disabled = false;
      return;
    }
    if (error) {
      console.error("Profile shout failed:", error.message);
      setStatus(form, `Message could not be posted: ${error.message}`, true);
      button.disabled = false;
      return;
    }
    let notificationError;
    try {
      ({ error: notificationError } = await supabase.functions.invoke(
        "community-shout-notification",
        { body: { shout_id: shoutId } },
      ));
    } catch (requestError) {
      notificationError = requestError;
    }
    if (notificationError) {
      console.error("Shout email notification delivery failed:", notificationError);
    }
    await onChange();
    if (notificationError) {
      const status = document.querySelector("#profile-action-status");
      if (status) {
        status.textContent =
          "Your message was posted, but its email notification could not be sent. ";
        const retryButton = document.createElement("button");
        retryButton.className = "button button-outline profile-shout-email-retry";
        retryButton.type = "button";
        retryButton.dataset.shoutId = shoutId;
        retryButton.textContent = "Retry email";
        status.append(retryButton);
        status.classList.add("member-error");
      }
    }
  });
}
