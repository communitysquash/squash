import { escapeHtml } from "../../../shared/html.js";
import { renderAvatarReviewPanel } from "../../../Admin/admin.js";
import { getAvatarUrl } from "./avatars.js";



function formatDate(value) {
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Date unavailable"
    : date.toLocaleString([], {
        dateStyle: "medium",
        timeStyle: "short",
      });
}

function initials(name) {
  return String(name || "Member")
    .trim()
    .split(/\s+/)
    .slice(0, 2)
    .map((part) => part[0] || "")
    .join("")
    .toUpperCase();
}

function renderProfile(author, avatarUrl) {
  return `
    <aside class="forum-author" aria-label="About ${escapeHtml(author.author_name)}">
      <div class="forum-avatar">
        ${avatarUrl ? `<img src="${escapeHtml(avatarUrl)}" alt="" />` : `<span aria-hidden="true">${escapeHtml(initials(author.author_name))}</span>`}
      </div>
      ${author.is_moderator ? `<span class="forum-author-role">${escapeHtml(author.profile_title)}</span>` : ""}
      ${author.author_player_key ? `<button type="button" class="forum-author-name forum-author-link" data-player-profile-key="${escapeHtml(author.author_player_key)}">${escapeHtml(author.author_name)}</button>` : `<strong class="forum-author-name">${escapeHtml(author.author_name)}</strong>`}
      <span class="forum-author-level">Level ${escapeHtml(author.level)}</span>
      <span class="forum-author-posts">${Number(author.post_count).toLocaleString()} posts</span>
    </aside>
  `;
}

function renderComposeTopic(access) {
  if (!access.can_create_topic) {
    return `
      <div class="forum-locked-note">
        <strong>Topic creation is locked</strong>
        <span>You need a linked player profile and level ${escapeHtml(access.posting_level)} to start a topic.</span>
      </div>
    `;
  }

  return `
    <details class="forum-compose">
      <summary class="button button-outline">Start a new topic <span aria-hidden="true">＋</span></summary>
      <form id="forum-topic-form" class="forum-form">
        <label>
          <span>Topic title</span>
          <input name="title" type="text" maxlength="120" required placeholder="What would you like to discuss?" />
        </label>
        <label>
          <span>Your first post</span>
          <textarea name="body" rows="5" maxlength="10000" required placeholder="Start the conversation…"></textarea>
        </label>
        <button class="button button-primary" type="submit">Post topic</button>
        <p class="forum-form-status member-note" role="status" aria-live="polite"></p>
      </form>
    </details>
  `;
}

function renderTopicList(topics, access) {
  if (!topics.length) {
    return `
      <div class="forum-empty">
        <span class="stats-empty-mark" aria-hidden="true">01</span>
        <h2>Start the first discussion</h2>
        <p>There are no topics yet. Open a conversation with the community.</p>
      </div>
    `;
  }

  return `
    <div class="table-wrap forum-topic-wrap">
      <table class="member-table forum-topic-table">
        <thead>
          <tr>
            <th scope="col">Topic</th>
            <th scope="col">Started by</th>
            <th scope="col">Posts</th>
            <th scope="col">Latest activity</th>
          </tr>
        </thead>
        <tbody>
          ${topics
            .map(
              (topic) => `
                <tr>
                  <td>
                    ${topic.is_sticky ? '<span class="forum-topic-flag">Sticky</span>' : ""}
                    ${topic.is_locked ? '<span class="forum-topic-flag forum-topic-locked-flag">Locked</span>' : ""}
                    <button class="forum-topic-open" type="button" data-topic-id="${escapeHtml(topic.topic_id)}">
                      ${escapeHtml(topic.title)}
                    </button>
                  </td>
                  <td>${topic.author_player_key ? `<button type="button" class="forum-author-link" data-player-profile-key="${escapeHtml(topic.author_player_key)}">${escapeHtml(topic.author_name)}</button>` : escapeHtml(topic.author_name)}</td>
                  <td>${Number(topic.post_count).toLocaleString()}</td>
                  <td>
                    <span class="forum-latest-date">${escapeHtml(formatDate(topic.latest_post_at))}</span>
                    <span class="forum-latest-author">by ${topic.latest_author_player_key ? `<button type="button" class="forum-author-link" data-player-profile-key="${escapeHtml(topic.latest_author_player_key)}">${escapeHtml(topic.latest_author_name)}</button>` : escapeHtml(topic.latest_author_name)}</span>
                  </td>
                </tr>
              `,
            )
            .join("")}
        </tbody>
      </table>
    </div>
    ${!access.can_create_topic || !access.can_reply ? `<p class="member-note">Your current level is ${escapeHtml(access.member_level)}. Starting topics requires level ${escapeHtml(access.posting_level)}; replying requires level ${escapeHtml(access.reply_level)}.</p>` : ""}
  `;
}

function renderPost(post, access, avatarUrl, opts = {}) {
  const content = post.is_removed
    ? '<p class="forum-removed">This post was removed by a moderator.</p>'
    : `<div class="forum-post-body">${escapeHtml(post.body).replace(/\r?\n/g, "<br>")}</div>`;
  const editing = access.can_edit && post.is_own_post && !post.is_removed;
  const editForm = `
    <form class="forum-form forum-edit-form" data-edit-post-id="${escapeHtml(post.post_id)}" hidden>
      <label>
        <span>Edit your post</span>
        <textarea name="body" rows="5" maxlength="10000" required>${escapeHtml(post.body)}</textarea>
      </label>
      <div class="forum-form-actions">
        <button class="button button-primary" type="submit">Save changes</button>
        <button class="button button-outline forum-cancel-edit" type="button">Cancel</button>
      </div>
      <p class="forum-form-status member-note" role="status" aria-live="polite"></p>
    </form>
  `;

  return `
    <article class="forum-post${post.is_own_post ? " forum-post-own" : ""}">
      ${renderProfile(post, avatarUrl)}
      <div class="forum-post-content">
        <header class="forum-post-meta">
          <span>Posted ${escapeHtml(formatDate(post.created_at))}</span>
          ${post.edited_at ? `<span>Edited ${escapeHtml(formatDate(post.edited_at))}</span>` : ""}
          ${editing ? `<button class="forum-edit-toggle" type="button" data-post-id="${escapeHtml(post.post_id)}">Edit</button>` : ""}
          ${post.is_own_post && !access.can_edit && !post.is_removed ? `<span class="forum-unlock-note">Edit unlocks at level ${escapeHtml(access.edit_level)}</span>` : ""}
          ${((access.is_moderator || opts.canRemoveGroupPost) && !post.is_removed) ? `<button class="forum-remove-post" type="button" data-post-id="${escapeHtml(post.post_id)}">Remove</button>` : ""}
        </header>
        ${editing ? `${content}${editForm}` : content}
      </div>
    </article>
  `;
}

function renderReplyForm(access, isLocked) {
  if (isLocked) {
    return `
      <div class="forum-locked-note">
        <strong>This topic is locked</strong>
        <span>Moderators have closed this discussion to new replies.</span>
      </div>
    `;
  }

  if (!access.can_reply) {
    return `
      <div class="forum-locked-note">
        <strong>Replies are locked</strong>
        <span>You need a linked player profile and level ${escapeHtml(access.reply_level)} to reply.</span>
      </div>
    `;
  }

  return `
    <form id="forum-reply-form" class="forum-form forum-reply-form">
      <label>
        <span>Write a reply</span>
        <textarea name="body" rows="5" maxlength="10000" required placeholder="Add to the discussion…"></textarea>
      </label>
      <button class="button button-primary" type="submit">Post reply</button>
      <p class="forum-form-status member-note" role="status" aria-live="polite"></p>
    </form>
  `;
}

async function renderTopic(supabase, topicId, access, opts = {}) {
  const { data, error } = await supabase.rpc("community_get_topic", {
    target_topic_id: topicId,
  });
  if (error) {
    console.error("Community topic load failed:", error.message);
    return `
      <section class="member-panel">
        <p class="member-error">This topic could not be loaded. It may have been removed or the forum database update may not have been applied.</p>
        <button class="button button-outline forum-back" type="button">Back to topics</button>
      </section>
    `;
  }

  const posts = data || [];
  if (!posts.length) {
    return `
      <section class="member-panel">
        <p class="member-copy">This topic is empty or is no longer available.</p>
        <button class="button button-outline forum-back" type="button">Back to topics</button>
      </section>
    `;
  }

  const topicIsLocked = posts[0].is_locked;
  const topicIsSticky = posts[0].is_sticky;
  const avatarUrls = await Promise.all(
    posts.map((post) =>
      post.approved_avatar_path
        ? getAvatarUrl(supabase, post.approved_avatar_path)
        : Promise.resolve(null),
    ),
  );

  return `
    <div class="forum-topic-detail">
      <div class="forum-topic-detail-heading">
        <button class="button button-outline forum-back" type="button">← All topics</button>
        <div>
          <p class="member-eyebrow">${opts.groupId ? "GROUP DISCUSSION" : "COMMUNITY DISCUSSION"}</p>
          <h2 class="forum-topic-title">
            ${topicIsSticky ? '<span class="forum-topic-flag">Sticky</span>' : ""}
            ${topicIsLocked ? '<span class="forum-topic-flag forum-topic-locked-flag">Locked</span>' : ""}
            ${escapeHtml(posts[0].topic_title)}
          </h2>
        </div>
      </div>
      ${
        access.is_moderator
          ? `<div class="forum-moderation-controls" aria-label="Topic moderation">
               <button class="button button-outline forum-topic-lock-toggle" type="button" data-topic-id="${escapeHtml(topicId)}" data-lock-topic="${topicIsLocked ? "false" : "true"}">
                 ${topicIsLocked ? "Unlock topic" : "Lock topic"}
               </button>
               <button class="button button-outline forum-topic-sticky-toggle" type="button" data-topic-id="${escapeHtml(topicId)}" data-make-sticky="${topicIsSticky ? "false" : "true"}">
                 ${topicIsSticky ? "Unsticky topic" : "Make sticky"}
               </button>
             </div>`
          : ""
      }
      <div class="forum-post-list">
        ${posts.map((post, index) => renderPost(post, access, avatarUrls[index], opts)).join("")}
      </div>
      <section class="member-panel forum-reply-panel" aria-label="Reply to this topic">
        ${renderReplyForm(access, topicIsLocked)}
      </section>
    </div>
  `;
}

let activeTopicId = null;
let activeForumGroupId = null;

export function setActiveForumThread(groupId, topicId) {
  activeForumGroupId = groupId || null;
  activeTopicId = topicId || null;
}

export async function renderCommunityPage(supabase, profile) {
  if (!profile.player_key) {
    return `
      <section class="member-panel">
        <p class="member-error">A linked player profile is required to enter the community forum.</p>
      </section>
    `;
  }

  const { data: accessRows, error: accessError } = await supabase.rpc(
    "community_forum_access",
  );
  if (accessError) {
    console.error("Community access check failed:", accessError.message);
    return `
      <section class="member-panel">
        <p class="member-error">The community forum could not check your access. Please check that the latest community forum database update has been applied.</p>
      </section>
    `;
  }
  const access = accessRows?.[0];
  if (!access?.can_enter) {
    return `
      <section class="member-panel">
        <p class="member-error">${profile.player_key ? "Forum access is disabled for this account. A linked parent can change this setting from their account page." : "A linked player profile is required to enter the community forum."}</p>
      </section>
    `;
  }

  const { data: groupRows, error: groupsError } = await supabase.rpc(
    "community_list_groups",
  );
  if (groupsError) {
    console.error("Forum groups load failed:", groupsError.message);
  }
  const allGroups = groupRows || [];
  const forumGroups = access.is_moderator
    ? allGroups
    : allGroups.filter((group) => group.my_role);
  if (
    activeForumGroupId &&
    !forumGroups.some((group) => group.group_id === activeForumGroupId)
  ) {
    activeForumGroupId = null;
  }
  const activeGroup = forumGroups.find(
    (group) => group.group_id === activeForumGroupId,
  );
  const canRemoveGroupPosts =
    Boolean(activeGroup) &&
    (["owner", "admin"].includes(activeGroup.my_role) || access.is_moderator);

  let content;
  if (activeTopicId) {
    content = await renderTopic(supabase, activeTopicId, access, {
      groupId: activeForumGroupId,
      canRemoveGroupPost: canRemoveGroupPosts,
    });
  } else {
    const { data: topics, error } = await supabase.rpc(
      activeForumGroupId ? "community_list_group_topics" : "community_list_topics",
      activeForumGroupId ? { target_group_id: activeForumGroupId } : undefined,
    );
    if (error) {
      console.error("Community topics load failed:", error.message);
      content = `
        <section class="member-panel">
          <p class="member-error">Forum topics could not be loaded. Please try again later.</p>
        </section>
      `;
    } else {
      content = renderTopicList(topics || [], access);
    }
  }

  return `
    <section id="community-forum" class="member-page community-forum" aria-labelledby="community-title">
      <header class="member-heading">
        <div>
          <p class="member-eyebrow">THE SQUASH COMMUNITY</p>
          <h1 id="community-title">Community</h1>
          <p class="member-copy">A member forum for squash conversations and questions. Posts use your linked player profile.</p>
        </div>
        ${activeTopicId ? "" : renderComposeTopic(access)}
      </header>
      <nav class="forum-tabs" aria-label="Forum sections">
        <button type="button" class="forum-tab${activeForumGroupId ? "" : " is-active"}" data-forum-tab="">Community</button>
        ${forumGroups
          .map(
            (group) => `
              <button type="button" class="forum-tab${activeForumGroupId === group.group_id ? " is-active" : ""}" data-forum-tab="${escapeHtml(group.group_id)}">${escapeHtml(group.name)}</button>`,
          )
          .join("")}
      </nav>
      ${access.is_moderator ? await renderAvatarReviewPanel(supabase) : ""}
      ${content}
      <p id="community-status" class="member-note" role="status" aria-live="polite"></p>
    </section>
  `;
}

function setFormStatus(form, message, isError = false) {
  const status = form.querySelector(".forum-form-status");
  if (!status) return;
  status.textContent = message;
  status.classList.toggle("member-error", isError);
}

export function connectCommunityControls(supabase, profile, onChange) {
  const forum = document.querySelector("#community-forum");
  if (!forum || !profile.player_key) return;

  forum.addEventListener("click", async (event) => {
    const forumTab = event.target.closest("[data-forum-tab]");
    if (forumTab) {
      activeForumGroupId = forumTab.dataset.forumTab || null;
      activeTopicId = null;
      await onChange();
      return;
    }

    const topicButton = event.target.closest(".forum-topic-open");
    if (topicButton) {
      activeTopicId = topicButton.dataset.topicId;
      await onChange();
      return;
    }

    if (event.target.closest(".forum-back")) {
      activeTopicId = null;
      await onChange();
      return;
    }

    const topicAction = event.target.closest(
      ".forum-topic-lock-toggle, .forum-topic-sticky-toggle",
    );
    if (topicAction) {
      topicAction.disabled = true;
      const isLockAction = topicAction.matches(".forum-topic-lock-toggle");
      const rpcName = isLockAction
        ? "community_set_topic_locked"
        : "community_set_topic_sticky";
      const params = isLockAction
        ? {
            target_topic_id: topicAction.dataset.topicId,
            lock_topic: topicAction.dataset.lockTopic === "true",
          }
        : {
            target_topic_id: topicAction.dataset.topicId,
            make_sticky: topicAction.dataset.makeSticky === "true",
          };
      try {
        const { error } = await supabase.rpc(rpcName, params);
        if (error) throw error;
      } catch (error) {
        console.error("Community topic moderation failed:", error.message);
        const status = document.querySelector("#community-status");
        if (status) status.textContent = "The topic setting could not be changed. Please try again.";
        topicAction.disabled = false;
        return;
      }
      await onChange();
      return;
    }

    const editButton = event.target.closest(".forum-edit-toggle");
    if (editButton) {
      const post = editButton.closest(".forum-post");
      post?.classList.toggle("forum-post-editing");
      const editor = post?.querySelector(".forum-edit-form");
      if (editor) {
        editor.hidden = !editor.hidden;
        const body = post.querySelector(".forum-post-body");
        if (body) body.hidden = !editor.hidden;
      }
      return;
    }

    if (event.target.closest(".forum-cancel-edit")) {
      const form = event.target.closest(".forum-edit-form");
      if (form) {
        form.hidden = true;
        const body = form.closest(".forum-post")?.querySelector(".forum-post-body");
        if (body) body.hidden = false;
      }
      return;
    }

    const removeButton = event.target.closest(".forum-remove-post");
    if (removeButton) {
      removeButton.disabled = true;
      if (!window.confirm("Remove this post from the community forum?")) {
        removeButton.disabled = false;
        return;
      }
      try {
        const { error } = await supabase.rpc(
          activeForumGroupId
            ? "community_remove_group_post"
            : "community_remove_post",
          {
            target_post_id: removeButton.dataset.postId,
          },
        );
        if (error) throw error;
      } catch (error) {
        console.error("Community moderation action failed:", error.message);
        const status = document.querySelector("#community-status");
        if (status) status.textContent = "The post could not be removed. Please try again.";
        removeButton.disabled = false;
        return;
      }
      await onChange();
    }
  });

  forum.addEventListener("submit", async (event) => {
    const form = event.target;
    if (!form.matches("#forum-topic-form, #forum-reply-form, .forum-edit-form")) {
      return;
    }
    event.preventDefault();
    const submitButton = form.querySelector('[type="submit"]');
    submitButton.disabled = true;
    const formData = new FormData(form);

    let result;
    try {
      if (form.id === "forum-topic-form") {
        result = activeForumGroupId
          ? await supabase.rpc("community_create_group_topic", {
              target_group_id: activeForumGroupId,
              topic_title: formData.get("title"),
              first_post: formData.get("body"),
            })
          : await supabase.rpc("community_create_topic", {
              topic_title: formData.get("title"),
              first_post: formData.get("body"),
            });
      } else if (form.id === "forum-reply-form") {
        result = activeForumGroupId
          ? await supabase.rpc("community_add_group_post", {
              target_topic_id: activeTopicId,
              post_body: formData.get("body"),
            })
          : await supabase.rpc("community_add_post", {
              target_topic_id: activeTopicId,
              post_body: formData.get("body"),
            });
      } else {
        result = await supabase.rpc("community_edit_post", {
          target_post_id: form.dataset.editPostId,
          post_body: formData.get("body"),
        });
      }

      if (result.error) throw result.error;
    } catch (error) {
      console.error("Community post action failed:", error.message);
      setFormStatus(
        form,
        `Your post could not be saved: ${error.message || "Please try again."}`,
        true,
      );
      submitButton.disabled = false;
      return;
    }

    if (form.id === "forum-topic-form") activeTopicId = result.data;
    await onChange();
  });
}
