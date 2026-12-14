import { escapeHtml } from "../../../shared/html.js";

let activeGroupId = null;
let activeTopicId = null;

function formatDate(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleDateString([], { dateStyle: "medium" });
}

function formatDateTime(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
}

export function resetGroupsView() {
  activeGroupId = null;
  activeTopicId = null;
}

async function rpcData(supabase, fn, args = {}) {
  const { data, error } = await supabase.rpc(fn, args);
  if (error) throw error;
  return data;
}

function groupsErrorPanel(error) {
  console.error("Groups load failed:", error?.message || error);
  return `
    <section class="member-panel">
      <h2>Groups</h2>
      <p class="member-error">Groups could not be loaded. Please check that migration 068 has been applied, then try again.</p>
    </section>
  `;
}

function requestStatusLabel(request) {
  if (request.kind === "invite") {
    return request.status === "pending"
      ? "Invitation pending your reply"
      : `Invitation ${request.status}`;
  }
  return request.status === "pending"
    ? "Application pending approval"
    : `Application ${request.status}`;
}

async function renderGroupDetail(supabase, profile) {
  const groupRows = await rpcData(supabase, "community_get_group", {
    target_group_id: activeGroupId,
  });
  const group = groupRows?.[0];
  if (!group) {
    activeGroupId = null;
    return renderGroupsList(supabase, profile);
  }

  const isGroupAdmin = ["owner", "admin"].includes(group.my_role) || profile?.role === "admin";
  const isMember = Boolean(group.my_role) || profile?.role === "admin";

  const [members, pendingRequests, myRequests, friends, events, forumAccess] =
    await Promise.all([
      rpcData(supabase, "community_list_group_members", {
        target_group_id: activeGroupId,
      }).catch(() => []),
      isGroupAdmin
        ? rpcData(supabase, "community_list_group_requests", {
            target_group_id: activeGroupId,
          }).catch(() => [])
        : Promise.resolve([]),
      rpcData(supabase, "community_my_group_requests").catch(() => []),
      isGroupAdmin
        ? supabase.rpc("community_list_friends").then(({ data }) => data?.friends || []).catch(() => [])
        : Promise.resolve([]),
      isMember
        ? rpcData(supabase, "community_list_sltc_events").catch(() => [])
        : Promise.resolve([]),
      rpcData(supabase, "community_forum_access").catch(() => null),
    ]);

  const upcomingEvents = events.filter(
    (event) => new Date(event.entry_deadline) >= new Date(),
  );
  const entriesByEvent = {};
  if (isGroupAdmin) {
    await Promise.all(
      upcomingEvents.map(async (event) => {
        try {
          const rows = await rpcData(supabase, "community_list_sltc_entries", {
            target_event_id: event.event_id,
          });
          entriesByEvent[event.event_id] = rows.find(
            (row) => row.group_id === activeGroupId,
          );
        } catch {
          entriesByEvent[event.event_id] = null;
        }
      }),
    );
  }

  let topics = [];
  let topicPosts = [];
  if (isMember && !activeTopicId) {
    topics = await rpcData(supabase, "community_list_group_topics", {
      target_group_id: activeGroupId,
    }).catch(() => []);
  }
  if (isMember && activeTopicId) {
    const rows = await rpcData(supabase, "community_get_topic", {
      target_topic_id: activeTopicId,
    }).catch(() => null);
    topicPosts = rows || [];
    if (!topicPosts.length) {
      activeTopicId = null;
      topics = await rpcData(supabase, "community_list_group_topics", {
        target_group_id: activeGroupId,
      }).catch(() => []);
    }
  }

  const myPending = myRequests.filter(
    (request) =>
      request.group_id === activeGroupId && request.status === "pending",
  );
  const memberIds = new Set(members.map((member) => member.user_id));
  const invitableFriends = friends.filter(
    (friend) =>
      friend.friend_user_id &&
      friend.profile_available &&
      !memberIds.has(friend.friend_user_id),
  );

  const roleLabel = (role) =>
    role === "owner" ? "Owner" : role === "admin" ? "Group admin" : "Member";

  const membersHtml = members
    .map(
      (member) => `
        <li>
          <span><strong>${escapeHtml(member.display_name || "Member")}</strong>
          <small>${escapeHtml(roleLabel(member.role))} · Level ${escapeHtml(member.level ?? 1)} · Joined ${escapeHtml(formatDate(member.joined_at))}</small></span>
          ${group.my_role === "owner" && member.role !== "owner" ? `
            <span>
              <select data-member-role-select="${escapeHtml(member.user_id)}" aria-label="Role for ${escapeHtml(member.display_name || "member")}">
                <option value="member" ${member.role === "member" ? "selected" : ""}>Member</option>
                <option value="admin" ${member.role === "admin" ? "selected" : ""}>Group admin</option>
              </select>
              <button type="button" class="button button-outline" data-member-remove="${escapeHtml(member.user_id)}">Remove</button>
            </span>` : ""}
        </li>`,
    )
    .join("");

  const requestsHtml = pendingRequests.length
    ? pendingRequests
        .map(
          (request) => `
            <li>
              <span><strong>${escapeHtml(request.display_name || "Member")}</strong>
              <small>${request.kind === "invite" ? `Invited by ${escapeHtml(request.requested_by_name || "a group admin")}` : "Applied to join"} · ${escapeHtml(formatDate(request.created_at))}</small></span>
              <span>
                <button type="button" class="button button-primary" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="true">Approve</button>
                <button type="button" class="button button-outline" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="false">Decline</button>
              </span>
            </li>`,
        )
        .join("")
    : "<li>No pending requests.</li>";

  const sltcHtml = !isMember
    ? ""
    : `
      <section class="member-panel" aria-labelledby="group-sltc-title">
        <div class="member-kicker">SQUASH LEVELS TEAM CHALLENGE</div>
        <h2 id="group-sltc-title">Event entry</h2>
        ${
          upcomingEvents.length
            ? upcomingEvents
                .map((event) => {
                  const existing = entriesByEvent[event.event_id];
                  return `
                    <div class="group-sltc-event">
                      <h3>${escapeHtml(event.title)} — ${escapeHtml(formatDate(event.starts_at))}</h3>
                      <p class="member-copy">Entries close ${escapeHtml(formatDateTime(event.entry_deadline))}. ${escapeHtml(event.notes || "")}</p>
                      ${
                        existing
                          ? `<p class="member-copy">Entered by ${escapeHtml(existing.entered_by_name || "a group admin")}: <strong>${(existing.squad_names || []).map(escapeHtml).join(", ")}</strong>.</p>`
                          : ""
                      }
                      ${
                        isGroupAdmin
                          ? `
                            <form data-sltc-entry-form data-event-id="${escapeHtml(event.event_id)}">
                              <p class="member-copy">Pick up to five squad members:</p>
                              ${members
                                .map(
                                  (member) => `
                                    <label class="group-squad-option">
                                      <input type="checkbox" name="squad" value="${escapeHtml(member.user_id)}" />
                                      ${escapeHtml(member.display_name || "Member")}
                                    </label>`,
                                )
                                .join("")}
                              <button type="submit" class="button button-primary">${existing ? "Update entry" : "Enter group"}</button>
                            </form>`
                          : `<p class="member-note">Only group admins can enter the group. Ask an admin to submit the squad.</p>`
                      }
                    </div>`;
                })
                .join("")
            : `<p class="member-copy">No upcoming SLTC events are open for entry.</p>`
        }
      </section>`;

  const forumHtml = !isMember
    ? ""
    : activeTopicId && topicPosts.length
      ? `
        <section class="member-panel" aria-labelledby="group-forum-title">
          <div class="member-kicker">GROUP FORUM</div>
          <h2 id="group-forum-title">${escapeHtml(topicPosts[0].topic_title || "Topic")}</h2>
          <button type="button" class="button button-outline" data-topic-back>Back to topics</button>
          <ol class="profile-activity-list">
            ${topicPosts
              .map(
                (post) => `
                  <li class="profile-activity-item">
                    <div class="profile-activity-content">
                      <time class="profile-feed-date">${escapeHtml(formatDateTime(post.created_at))}</time>
                      <p><strong>${escapeHtml(post.author_name || "Member")}</strong></p>
                      <p>${escapeHtml(post.is_removed ? "This post was removed." : post.body || "")}</p>
                      ${isGroupAdmin && !post.is_removed ? `<button type="button" class="button button-outline" data-post-remove="${escapeHtml(post.post_id)}">Remove post</button>` : ""}
                    </div>
                  </li>`,
              )
              .join("")}
          </ol>
          ${
            forumAccess?.can_reply && topicPosts[0].is_locked === false
              ? `
                <form id="group-post-form" class="account-form">
                  <label><span>Reply</span><textarea name="body" rows="3" maxlength="10000" required></textarea></label>
                  <button type="submit" class="button button-primary">Post reply</button>
                </form>`
              : ""
          }
        </section>`
      : `
        <section class="member-panel" aria-labelledby="group-forum-title">
          <div class="member-kicker">GROUP FORUM</div>
          <h2 id="group-forum-title">Discussion</h2>
          ${
            topics.length
              ? `<ul class="group-topic-list">${topics
                  .map(
                    (topic) => `
                      <li>
                        <button type="button" class="group-topic-link" data-topic-open="${escapeHtml(topic.topic_id)}">
                          <strong>${escapeHtml(topic.title)}</strong>
                          <small>${escapeHtml(topic.author_name || "Member")} · ${Number(topic.post_count || 0)} posts · latest ${escapeHtml(formatDate(topic.latest_post_at))}</small>
                        </button>
                      </li>`,
                  )
                  .join("")}</ul>`
              : `<p class="member-copy">No topics yet — start the first conversation below.</p>`
          }
          ${
            forumAccess?.can_create_topic
              ? `
                <form id="group-topic-form" class="account-form">
                  <label><span>New topic title</span><input name="title" type="text" minlength="3" maxlength="120" required /></label>
                  <label><span>First post</span><textarea name="body" rows="4" maxlength="10000" required></textarea></label>
                  <button type="submit" class="button button-primary">Start topic</button>
                </form>`
              : ""
          }
        </section>`;

  return `
    <section class="member-page groups-page">
      <button type="button" class="button button-outline profile-back" data-group-back>← All groups</button>
      <section class="member-panel">
        <div class="member-kicker">GROUP</div>
        <h2>${escapeHtml(group.name)}</h2>
        <p class="member-copy">${escapeHtml(group.description || "")}</p>
        <p class="member-note">Founded by ${escapeHtml(group.creator_name || "a member")} · ${Number(group.member_count || 0)} members${group.my_role ? ` · You are ${escapeHtml(roleLabel(group.my_role).toLowerCase())}` : ""}</p>
        ${
          !group.my_role
            ? myPending.length
              ? myPending
                  .map(
                    (request) => `
                      <p class="member-note">${escapeHtml(requestStatusLabel(request))}.</p>
                      ${
                        request.kind === "invite"
                          ? `<button type="button" class="button button-primary" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="true">Accept invitation</button>
                             <button type="button" class="button button-outline" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="false">Decline</button>`
                          : ""
                      }`,
                  )
                  .join("")
              : `<button type="button" class="button button-primary" data-group-apply="${escapeHtml(group.group_id)}">Apply to join</button>`
            : `<button type="button" class="button button-outline" data-group-leave="${escapeHtml(group.group_id)}">${group.my_role === "owner" ? "Delete group (owner leaving)" : "Leave group"}</button>`
        }
        <p id="groups-status" class="member-note" role="status" aria-live="polite"></p>
      </section>

      ${
        isGroupAdmin
          ? `
            <section class="member-panel" aria-labelledby="group-requests-title">
              <div class="member-kicker">MEMBERSHIP</div>
              <h2 id="group-requests-title">Requests and invitations</h2>
              <ul class="group-member-list">${requestsHtml}</ul>
              ${
                invitableFriends.length
                  ? `
                    <form id="group-invite-form" class="account-form">
                      <label><span>Invite a friend</span>
                        <select name="target_user" required>
                          <option value="">Choose a friend…</option>
                          ${invitableFriends
                            .map(
                              (friend) =>
                                `<option value="${escapeHtml(friend.friend_user_id)}">${escapeHtml(friend.friend_name)}</option>`,
                            )
                            .join("")}
                        </select>
                      </label>
                      <button type="submit" class="button button-outline">Send invitation</button>
                    </form>`
                  : ""
              }
            </section>`
          : ""
      }

      <section class="member-panel" aria-labelledby="group-members-title">
        <div class="member-kicker">MEMBERS</div>
        <h2 id="group-members-title">Who's in the group</h2>
        <ul class="group-member-list">${membersHtml || "<li>No members listed.</li>"}</ul>
      </section>

      ${forumHtml}
      ${sltcHtml}
    </section>
  `;
}

async function renderGroupsList(supabase, profile) {
  const [groups, myRequests, canCreate] = await Promise.all([
    rpcData(supabase, "community_list_groups"),
    rpcData(supabase, "community_my_group_requests").catch(() => []),
    supabase
      .rpc("community_can_use", { ability: "create_group" })
      .then(({ data }) => data === true)
      .catch(() => false),
  ]);

  const groupsById = new Map(groups.map((group) => [group.group_id, group]));
  const pendingIncoming = myRequests.filter(
    (request) => request.kind === "invite" && request.status === "pending",
  );

  return `
    <section class="member-page groups-page">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">TEAMS AND CLUBS OF PLAYERS</p>
          <h1>Groups</h1>
          <p class="member-copy">Squash groups inside the members area: form a team, invite players, plan in your own forum, and enter Squash Levels Team Challenge events. Creating a group unlocks at level 10.</p>
        </div>
      </header>

      ${
        pendingIncoming.length
          ? `
            <section class="member-panel" aria-labelledby="group-invites-title">
              <div class="member-kicker">INVITATIONS</div>
              <h2 id="group-invites-title">Waiting for your reply</h2>
              <ul class="group-member-list">
                ${pendingIncoming
                  .map(
                    (request) => `
                      <li>
                        <span><strong>${escapeHtml(groupsById.get(request.group_id)?.name || "A group")}</strong>
                        <small>Invited by ${escapeHtml(request.requested_by_name || "a group admin")}</small></span>
                        <span>
                          <button type="button" class="button button-primary" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="true">Accept</button>
                          <button type="button" class="button button-outline" data-request-respond="${escapeHtml(request.request_id)}" data-request-accept="false">Decline</button>
                        </span>
                      </li>`,
                  )
                  .join("")}
              </ul>
            </section>`
          : ""
      }

      ${
        canCreate
          ? `
            <section class="member-panel" aria-labelledby="create-group-title">
              <div class="member-kicker">START SOMETHING</div>
              <h2 id="create-group-title">Create a group</h2>
              <form id="group-create-form" class="account-form">
                <label><span>Group name</span><input name="name" type="text" minlength="3" maxlength="80" required /></label>
                <label><span>Description</span><textarea name="description" rows="3" maxlength="500"></textarea></label>
                <button type="submit" class="button button-primary">Create group</button>
              </form>
            </section>`
          : `
            <section class="member-panel">
              <p class="member-copy">You unlock group creation at <strong>level 10</strong>. Until then, you can still apply to join any group below.</p>
            </section>`
      }

      <section class="member-panel" aria-labelledby="all-groups-title">
        <div class="member-kicker">LISTED GROUPS</div>
        <h2 id="all-groups-title">All groups</h2>
        <p id="groups-status" class="member-note" role="status" aria-live="polite"></p>
        ${
          groups.length
            ? `<ul class="group-card-list">${groups
                .map(
                  (group) => `
                    <li class="group-card">
                      <h3>${escapeHtml(group.name)}</h3>
                      <p class="member-copy">${escapeHtml(group.description || "")}</p>
                      <p class="member-note">${Number(group.member_count || 0)} members · by ${escapeHtml(group.creator_name || "a member")}${group.my_role ? ` · You: ${escapeHtml(group.my_role)}` : group.my_request_status ? ` · ${escapeHtml(group.my_request_status === "application:pending" ? "Application pending" : group.my_request_status === "invite:pending" ? "Invitation pending" : group.my_request_status)}` : ""}</p>
                      <button type="button" class="button button-outline" data-group-open="${escapeHtml(group.group_id)}">Open group</button>
                    </li>`,
                )
                .join("")}</ul>`
            : `<p class="member-copy">No groups yet. The first level 10 player can create one above.</p>`
        }
      </section>
    </section>
  `;
}

export async function renderGroupsPage(supabase, profile) {
  try {
    return activeGroupId
      ? await renderGroupDetail(supabase, profile)
      : await renderGroupsList(supabase, profile);
  } catch (error) {
    return groupsErrorPanel(error);
  }
}

export function connectGroupsControls(supabase, onChange = () => {}) {
  const page = document.querySelector(".groups-page");
  if (!page) return;

  const setStatus = (message, isError = false) => {
    const status = page.querySelector("#groups-status");
    if (!status) return;
    status.textContent = message;
    status.classList.toggle("member-error", isError);
  };

  const run = async (action, successMessage) => {
    try {
      const result = await action();
      await onChange();
      const refreshed = document.querySelector("#groups-status");
      if (refreshed && successMessage) {
        refreshed.textContent = successMessage;
      }
      return result;
    } catch (error) {
      console.error("Group action failed:", error);
      setStatus(error.message || "That didn't work. Please try again.", true);
      return null;
    }
  };

  page.addEventListener("click", async (event) => {
    const openButton = event.target.closest("[data-group-open]");
    if (openButton) {
      activeGroupId = openButton.dataset.groupOpen;
      activeTopicId = null;
      await onChange();
      return;
    }
    if (event.target.closest("[data-group-back]")) {
      activeGroupId = null;
      activeTopicId = null;
      await onChange();
      return;
    }
    if (event.target.closest("[data-topic-back]")) {
      activeTopicId = null;
      await onChange();
      return;
    }
    const topicButton = event.target.closest("[data-topic-open]");
    if (topicButton) {
      activeTopicId = topicButton.dataset.topicOpen;
      await onChange();
      return;
    }
    const applyButton = event.target.closest("[data-group-apply]");
    if (applyButton) {
      await run(
        () =>
          rpcData(supabase, "community_request_to_join", {
            target_group_id: applyButton.dataset.groupApply,
          }),
        "Application sent. A group admin will review it.",
      );
      return;
    }
    const respondButton = event.target.closest("[data-request-respond]");
    if (respondButton) {
      await run(
        () =>
          rpcData(supabase, "community_respond_group_request", {
            target_request_id: respondButton.dataset.requestRespond,
            accept_request: respondButton.dataset.requestAccept === "true",
          }),
        respondButton.dataset.requestAccept === "true"
          ? "Done."
          : "Request declined.",
      );
      return;
    }
    const removeMemberButton = event.target.closest("[data-member-remove]");
    if (removeMemberButton && confirm("Remove this member from the group?")) {
      await run(
        () =>
          rpcData(supabase, "community_remove_group_member", {
            target_group_id: activeGroupId,
            target_user_id: removeMemberButton.dataset.memberRemove,
          }),
        "Member removed.",
      );
      return;
    }
    const leaveButton = event.target.closest("[data-group-leave]");
    if (leaveButton && confirm("Leave this group? This cannot be undone.")) {
      const result = await run(
        () =>
          rpcData(supabase, "community_leave_group", {
            target_group_id: leaveButton.dataset.groupLeave,
          }),
        "You have left the group.",
      );
      if (result !== null) {
        activeGroupId = null;
        activeTopicId = null;
        await onChange();
      }
      return;
    }
    const removePostButton = event.target.closest("[data-post-remove]");
    if (removePostButton && confirm("Remove this post?")) {
      await run(
        () =>
          rpcData(supabase, "community_remove_group_post", {
            target_post_id: removePostButton.dataset.postRemove,
          }),
        "Post removed.",
      );
    }
  });

  page.addEventListener("change", async (event) => {
    const roleSelect = event.target.closest("[data-member-role-select]");
    if (!roleSelect) return;
    await run(
      () =>
        rpcData(supabase, "community_set_group_member_role", {
          target_group_id: activeGroupId,
          target_user_id: roleSelect.dataset.memberRoleSelect,
          target_role: roleSelect.value,
        }),
      "Role updated.",
    );
  });

  page.addEventListener("submit", async (event) => {
    const form = event.target;
    if (form.id === "group-create-form") {
      event.preventDefault();
      const data = new FormData(form);
      const created = await run(
        () =>
          rpcData(supabase, "community_create_group", {
            group_name: String(data.get("name") || ""),
            group_description: String(data.get("description") || ""),
          }),
        null,
      );
      if (created) {
        activeGroupId = created;
        activeTopicId = null;
        await onChange();
      }
      return;
    }
    if (form.id === "group-invite-form") {
      event.preventDefault();
      const data = new FormData(form);
      await run(
        () =>
          rpcData(supabase, "community_invite_group_member", {
            target_group_id: activeGroupId,
            target_user_id: String(data.get("target_user") || ""),
          }),
        "Invitation sent.",
      );
      return;
    }
    if (form.id === "group-topic-form") {
      event.preventDefault();
      const data = new FormData(form);
      const topicId = await run(
        () =>
          rpcData(supabase, "community_create_group_topic", {
            target_group_id: activeGroupId,
            topic_title: String(data.get("title") || ""),
            first_post: String(data.get("body") || ""),
          }),
        null,
      );
      if (topicId) {
        activeTopicId = topicId;
        await onChange();
      }
      return;
    }
    if (form.id === "group-post-form") {
      event.preventDefault();
      const data = new FormData(form);
      await run(
        () =>
          rpcData(supabase, "community_add_group_post", {
            target_topic_id: activeTopicId,
            post_body: String(data.get("body") || ""),
          }),
        "Reply posted.",
      );
      return;
    }
    if (form.dataset.sltcEntryForm !== undefined) {
      event.preventDefault();
      const squad = form.querySelectorAll("input[name='squad']:checked");
      if (!squad.length || squad.length > 5) {
        setStatus("Pick between 1 and 5 squad members.", true);
        return;
      }
      await run(
        () =>
          rpcData(supabase, "community_enter_sltc", {
            target_event_id: form.dataset.eventId,
            target_group_id: activeGroupId,
            squad_user_ids: [...squad].map((input) => input.value),
          }),
        "SLTC entry saved.",
      );
    }
  });
}
