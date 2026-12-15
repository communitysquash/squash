const competitionPointsLabels = {
  boxleagues: "Box League points",
  generationcup: "Generation Cup points",
  juniorclubnight: "Junior Handicap points",
  peteroberts: "Handicap points",
  racketballclubnight: "Racketball Handicap points",
  sltc: "Squash Levels Team Challenge points",
  titles: "Community Points",
  helper: "Community Points",
  teams: "Community Points",
  ladies_teams: "Community Points",
  racketball_teams: "Community Points",
};

const competitionNames = {
  boxleagues: "Box Leagues",
  generationcup: "Generation Cup",
  juniorclubnight: "Junior Handicap",
  peteroberts: "Wednesday Handicap",
  racketballclubnight: "Racketball Handicap",
  sltc: "Squash Levels Team Challenge",
  titles: "Titles",
  helper: "Helping out",
  teams: "Main teams",
  ladies_teams: "Ladies teams",
  racketball_teams: "Racketball teams",
};

export function competitionPointsLabel(competitionId) {
  return competitionPointsLabels[competitionId] || "competition points";
}

export function competitionName(competitionId) {
  return competitionNames[competitionId] || String(competitionId || "Competition");
}
