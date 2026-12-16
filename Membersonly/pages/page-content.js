import { renderPageContent as renderPublicPageContent } from "../../Public/pages/page-content.js";
import { renderAdminPage } from "../../Admin/admin.js";
import { renderMemberAccount, renderMyTitles } from "./members/account.js";
import {
  connectCommunityControls,
  renderCommunityPage,
  setActiveForumThread,
} from "./members/community.js";
import {
  connectGroupsControls,
  getActiveGroupProfileId,
  renderCreateGroupPage,
  renderGroupProfilePage,
  renderGroupsPage,
  resetGroupEntered,
  setActiveGroupProfile,
} from "./members/groups.js";
import {
  connectMessagesControls,
  renderMessagesPage,
} from "./members/messages.js";
import {
  connectMemberPointsControls,
  renderMemberPoints,
} from "./members/points.js";
import { renderStatsPage } from "./stats/stats.js";

export async function renderMemberPage(section, page, supabase, user, profile) {
  if (section.id === "members" && page.id === "my-account") {
    return renderMemberAccount(supabase, user, profile);
  }

  if (section.id === "members" && page.id === "my-titles") {
    return renderMyTitles(supabase, user, profile);
  }

  if (section.id === "members" && page.id === "groups") {
    return renderGroupsPage(supabase, profile);
  }

  if (section.id === "members" && page.id === "create-group") {
    return renderCreateGroupPage(supabase, profile);
  }

  if (section.id === "members" && page.id === "group-profile") {
    return renderGroupProfilePage(supabase, profile);
  }

  if (section.id === "members" && page.id === "messages") {
    return renderMessagesPage(supabase);
  }

  if (section.id === "members" && page.id === "community") {
    return renderCommunityPage(supabase, profile);
  }

  if (section.id === "members" && page.id === "points") {
    return renderMemberPoints(supabase, profile);
  }

  if (section.id === "members" && page.id === "admin") {
    return renderAdminPage(supabase, profile);
  }

  if (section.id === "stats") {
    return renderStatsPage(supabase, page, profile);
  }

  return renderPublicPageContent(section, page);
}

export { connectCommunityControls, setActiveForumThread };
export { connectGroupsControls, getActiveGroupProfileId, resetGroupEntered, setActiveGroupProfile };
export { connectMessagesControls };
export { connectMemberPointsControls };
