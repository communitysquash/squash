const competitionPointsLabels = {
  boxleagues: "Box League points",
  generationcup: "Generation Cup points",
  juniorclubnight: "Junior Handicap points",
  peteroberts: "Handicap points",
  racketballclubnight: "Racketball Handicap points",
  sltc: "Squash Levels Team Challenge points",
};

const competitionNames = {
  boxleagues: "Box Leagues",
  generationcup: "Generation Cup",
  juniorclubnight: "Junior Handicap",
  peteroberts: "Wednesday Handicap",
  racketballclubnight: "Racketball Handicap",
  sltc: "Squash Levels Team Challenge",
};

export function competitionPointsLabel(competitionId) {
  return competitionPointsLabels[competitionId] || "competition points";
}

export function competitionName(competitionId) {
  return competitionNames[competitionId] || String(competitionId || "Competition");
}
