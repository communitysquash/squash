import { getAvatarUrl } from "../members/avatars.js";
import { renderProfileHero } from "./player-profile/hero.js";
import { toggleProfileFriendsPanel } from "./player-profile/friends-panel.js";
import { renderPlayerCompetitionsSection } from "./player-profile/competitions.js";
import { renderProfileActivityPanel } from "./player-profile/activity-feed.js";
import {
  renderShoutboxSection,
  handleShoutDelete,
  handleShoutEmailRetry,
  handleShoutSubmit,
} from "./player-profile/shoutbox.js";
import {
  handleMergeOpen,
  handleMergeNotSame,
  handleMergeSubmit,
} from "./player-profile/merge-control.js";

/**
 * Renders the full player profile page by composing the hero header,
 * player activity feed, and shout box sections.
 */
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
    supabase.rpc("community_player_progress_activity", {
      target_player_key: playerKey,
      include_all_history: true,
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

  const [avatarUrl, titleResult, clubPointsResult, playerGroupsResult, canMessageResult, presenceResult] = await Promise.all([
    profile.approved_avatar_path
      ? getAvatarUrl(supabase, profile.approved_avatar_path)
      : Promise.resolve(null),
    supabase.rpc("community_player_selected_title", {
      target_player_key: profile.player_key,
    }),
    supabase
      .from("member_competition_stats")
      .select("club_id, points")
      .eq("player_key", profile.player_key),
    supabase.rpc("community_player_groups", {
      target_player_key: profile.player_key,
    }),
    supabase.rpc("community_can_use", { ability: "private_messages" }),
    supabase.rpc("community_player_online", {
      target_player_key: profile.player_key,
    }),
  ]);
  if (titleResult.error) {
    console.error("Player title load failed:", titleResult.error.message);
  }
  if (clubPointsResult.error) {
    console.error("Player club points load failed:", clubPointsResult.error.message);
  }
  if (playerGroupsResult.error) {
    console.error("Player groups load failed:", playerGroupsResult.error.message);
  }
  const playerGroups = playerGroupsResult.data || [];
  const canSendPrivateMessage = canMessageResult.data === true;
  const presenceRow = presenceResult.error
    ? null
    : Array.isArray(presenceResult.data)
      ? presenceResult.data[0]
      : null;
  const presenceOnline = presenceResult.error
    ? null
    : presenceRow
      ? Boolean(presenceRow.is_online)
      : presenceResult.data === true;
  const presenceLastSeen = presenceRow?.last_seen_at || null;
  const selectedTitle = titleResult.data?.[0] || null;
  const pointsByClub = new Map();
  (clubPointsResult.data || []).forEach((row) => {
    const points = Number(row.points);
    if (!row.club_id || !Number.isFinite(points)) return;
    pointsByClub.set(row.club_id, (pointsByClub.get(row.club_id) || 0) + points);
  });
  const registeredClubs = [
    ["lee", "Lee"],
    ["abshot", "Abshot"],
    ["alverstoke", "Alverstoke"],
  ]
    .filter(([clubId]) => (pointsByClub.get(clubId) || 0) > 0)
    .map(([, label]) => label);
  const fullActivity = activityResult.data || [];
  const feedActivity = showAllActivity ? fullActivity : fullActivity.slice(0, 5);
  const isOwnPlayerProfile = profile.player_key === profile.viewer_player_key;

  const [heroHtml, competitionsHtml, activityHtml, shoutboxHtml] = await Promise.all([
    Promise.resolve(renderProfileHero(profile, avatarUrl, isOwnPlayerProfile, selectedTitle, registeredClubs, playerGroups, canSendPrivateMessage, presenceOnline, presenceLastSeen)),
    renderPlayerCompetitionsSection(supabase, profile.player_key, fullActivity),
    Promise.resolve(
      renderProfileActivityPanel(
        feedActivity,
        showAllActivity,
        isOwnPlayerProfile,
        profile.player_name,
        profile.player_key,
        Boolean(profile.viewer_is_admin),
      ),
    ),
    renderShoutboxSection(supabase, profile, showAllShouts, isOwnPlayerProfile),
  ]);

  return `
    <section id="player-profile-page" class="member-page player-profile-page" aria-labelledby="player-profile-title">
      <button class="button button-outline profile-back" type="button">← Back to stats</button>
      ${heroHtml}
      ${shoutboxHtml}
      ${activityHtml}
      ${competitionsHtml}
    </section>
  `;
}

async function handleFriendToggle(supabase, button, setStatus, onChange, isAdd) {
  button.disabled = true;
  let result;
  try {
    result = isAdd
      ? await supabase.rpc("community_add_friend", {
          target_player_key: button.dataset.playerKey,
        })
      : await supabase.rpc("community_remove_friend_by_player_key", {
          target_player_key: button.dataset.playerKey,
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
}

/**
 * Attaches interactive event handlers for the player profile page.
 */
export function connectPlayerProfileControls(
  supabase,
  onChange,
  onHistoryChange,
  onActivityHistoryChange,
  onProfileMerge,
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
    const friendsToggle = event.target.closest(".player-profile-stat-toggle");
    if (friendsToggle) {
      await toggleProfileFriendsPanel(supabase, page, friendsToggle);
      return;
    }

    const notSameButton = event.target.closest(".profile-merge-not-same");
    if (notSameButton) {
      await handleMergeNotSame(supabase, notSameButton, setStatus);
      return;
    }

    const mergeButton = event.target.closest(".profile-merge-open");
    if (mergeButton) {
      await handleMergeOpen(supabase, page, mergeButton, setStatus);
      return;
    }

    const retryButton = event.target.closest(".profile-shout-email-retry");
    if (retryButton) {
      await handleShoutEmailRetry(supabase, retryButton, onChange);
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

    const feedDeleteButton = event.target.closest("[data-admin-feed-delete]");
    if (feedDeleteButton) {
      if (
        !confirm(
          "Delete this feed message? Points, levels and titles will not change.",
        )
      ) {
        return;
      }
      feedDeleteButton.disabled = true;
      const { error } = await supabase.rpc(
        "community_admin_delete_feed_activity",
        {
          target_activity_id: Number(feedDeleteButton.dataset.adminFeedDelete),
        },
      );
      if (error) {
        setStatus(
          null,
          `Feed message could not be deleted: ${error.message}`,
          true,
        );
        feedDeleteButton.disabled = false;
        return;
      }
      await onChange();
      return;
    }

    const deleteButton = event.target.closest(".profile-shout-delete");
    if (deleteButton) {
      await handleShoutDelete(supabase, deleteButton, setStatus, onChange);
      return;
    }

    const addButton = event.target.closest(".profile-friend-add");
    const removeButton = event.target.closest(".profile-friend-remove");
    if (addButton || removeButton) {
      await handleFriendToggle(
        supabase,
        addButton || removeButton,
        setStatus,
        onChange,
        Boolean(addButton),
      );
    }
  });

  page.addEventListener("submit", async (event) => {
    const mergeForm = event.target.closest(".profile-merge-form");
    if (mergeForm) {
      event.preventDefault();
      await handleMergeSubmit(supabase, mergeForm, setStatus, onProfileMerge);
      return;
    }

    const shoutForm = event.target.closest(".profile-shout-form");
    if (shoutForm) {
      event.preventDefault();
      await handleShoutSubmit(supabase, shoutForm, setStatus, onChange);
    }
  });
}
