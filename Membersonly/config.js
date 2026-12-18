import { sections as publicSections } from "../Public/config.js";

export const sections = [
  ...publicSections,
  {
    id: "members",
    label: "Members",
    pages: [
      { id: "my-account", label: "My Account", tabHidden: true },
      { id: "my-titles", label: "Your Titles", tabHidden: true },
      { id: "groups", label: "Groups" },
      { id: "create-group", label: "Create group", tabHidden: true },
      { id: "group-profile", label: "Group", tabHidden: true },
      { id: "messages", label: "Messages", tabHidden: true },
      { id: "community", label: "Community", linkedOnly: true },
      { id: "points", label: "My Squash" },
      { id: "admin", label: "Admin", adminOnly: true },
    ],
  },
  {
    id: "stats",
    label: "Stats",
    pages: [
      { id: "stats-overview", label: "Overview" },
      { id: "leaderboard", label: "Leaderboard" },
      { id: "box-leagues", label: "Box Leagues" },
      { id: "generation-cup", label: "Generation Cup" },
      { id: "junior-handicap", label: "Junior Handicap" },
      { id: "racketball-handicap", label: "Racketball Handicap" },
      {
        id: "squash-levels-team-challenge",
        label: "Squash Levels Team Challenge",
      },
      { id: "sltc-scorecards", label: "SLTC Scorecards", tabHidden: true },
      { id: "sltc-enter-results", label: "Enter SLTC Results", tabHidden: true },
      {
        id: "sltc-export-queue",
        label: "SquashLevels export queue",
        tabHidden: true,
      },
      { id: "wednesday-handicap", label: "Wednesday Handicap" },
      { id: "teams", label: "Teams" },
    ],
  },
];
