import { sections as publicSections } from "../Public/config.js";

export const sections = [
  ...publicSections,
  {
    id: "members",
    label: "Members",
    pages: [
      { id: "my-account", label: "My Account" },
      { id: "my-titles", label: "Your Titles", tabHidden: true },
      { id: "my-competitions", label: "My Competitions" },
      { id: "friends", label: "Friends" },
      { id: "groups", label: "Groups" },
      { id: "messages", label: "Messages", tabHidden: true },
      { id: "community", label: "Community", linkedOnly: true },
      { id: "points", label: "Points" },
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
      { id: "wednesday-handicap", label: "Wednesday Handicap" },
      { id: "teams", label: "Teams" },
    ],
  },
];
