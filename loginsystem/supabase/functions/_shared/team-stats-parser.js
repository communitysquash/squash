function decodeHtml(value) {
  return value
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&#(\d+);/g, (match, code) => String.fromCodePoint(Number(code)))
    .replace(/&#x([0-9a-f]+);/gi, (match, code) =>
      String.fromCodePoint(Number.parseInt(code, 16)),
    );
}

function textContent(html) {
  return decodeHtml(html.replace(/<[^>]*>/g, " "))
    .replace(/\s+/g, " ")
    .trim();
}

export function parseTeamPlayerList(html, { minMatchesPlayed = 0 } = {}) {
  const title = html.match(
    /class=["']title["'][^>]*>\s*Players in:\s*([^<]+)/i,
  )?.[1];
  const season = title?.match(/\b\d{4}\/\d{2,4}\b/)?.[0];
  if (!season) {
    throw new Error("The LeagueMaster player list did not identify its season.");
  }

  const players = new Map();
  for (const row of html.matchAll(/<tr\b[^>]*>([\s\S]*?)<\/tr>/gi)) {
    const link = row[1].match(
      /<a\b[^>]*href=["']([^"']*showplayer\?[^"']*)["'][^>]*>([\s\S]*?)<\/a>/i,
    );
    if (!link) continue;
    const url = new URL(
      decodeHtml(link[1]),
      "https://hampshiresquash.leaguemaster.co.uk",
    );
    const playerId = url.searchParams.get("playerid");
    const competitionId = url.searchParams.get("compid");
    const playerName = textContent(link[2]);
    if (!playerId || !/^\d+$/.test(playerId) || !playerName) continue;

    const cells = [...row[1].matchAll(/<td\b[^>]*>([\s\S]*?)<\/td>/gi)];
    const linkCellIndex = cells.findIndex((cell) =>
      /showplayer\?/i.test(cell[1]),
    );
    const matchesCell = cells
      .slice(linkCellIndex + 1)
      .map((cell) => textContent(cell[1]).replace(/,/g, ""))
      .find((text) => /^\d+$/.test(text));
    const matchesPlayed = matchesCell === undefined ? null : Number(matchesCell);
    if (
      minMatchesPlayed > 0 &&
      (matchesPlayed === null || matchesPlayed < minMatchesPlayed)
    ) {
      continue;
    }

    players.set(playerId, {
      source_player_id: playerId,
      competition_id: competitionId || "1",
      player_name: playerName,
      player_key: playerName.toLowerCase(),
      matches_played: matchesPlayed,
    });
  }

  if (!players.size) {
    throw new Error(`No players were found in LeagueMaster season ${season}.`);
  }

  return { season, players: [...players.values()] };
}

export function parseTeamNominations(html, expectedCompetition) {
  const title = textContent(
    html.match(/class=["']title["'][^>]*>([\s\S]*?)<\/td>/i)?.[1] || "",
  );
  const titleMatch = title.match(
    /Nominations in\s+(.+?)\s+(\d{4}\/\d{2,4})/i,
  );
  if (!titleMatch) {
    throw new Error("The LeagueMaster nominations page did not identify its competition and season.");
  }
  const [, competitionName, season] = titleMatch;
  if (competitionName.trim().toLowerCase() !== expectedCompetition.toLowerCase()) {
    throw new Error(
      `The LeagueMaster nominations page is for ${competitionName.trim()}, not ${expectedCompetition}.`,
    );
  }

  const players = new Map();
  for (const row of html.matchAll(/<tr\b[^>]*>([\s\S]*?)<\/tr>/gi)) {
    const cells = [...row[1].matchAll(/<td\b[^>]*>([\s\S]*?)<\/td>/gi)];
    const playerLink = row[1].match(
      /<a\b[^>]*href=["']([^"']*showplayer\?[^"']*)["'][^>]*>([\s\S]*?)<\/a>/i,
    );
    if (!playerLink || cells.length < 2) continue;

    const url = new URL(
      decodeHtml(playerLink[1]),
      "https://hampshiresquash.leaguemaster.co.uk",
    );
    const playerId = url.searchParams.get("playerid");
    const competitionId = url.searchParams.get("compid");
    const playerName = textContent(playerLink[2]);
    const matchesPlayed = textContent(cells[cells.length - 1][1]).replace(/,/g, "");
    if (
      !playerId ||
      !/^\d+$/.test(playerId) ||
      !playerName ||
      !/^\d+$/.test(matchesPlayed) ||
      Number(matchesPlayed) < 1
    ) {
      continue;
    }

    players.set(playerId, {
      source_player_id: playerId,
      competition_id: competitionId || "1",
      player_name: playerName,
      player_key: playerName.toLowerCase(),
    });
  }

  return { season, players: [...players.values()] };
}

export function parseTeamPlayerStats(html, player) {
  const totals = html.match(
    /Played:\s*(\d+)[\s\S]*?Won:\s*(\d+)[\s\S]*?Lost:\s*(\d+)[\s\S]*?Draw:\s*(\d+)/i,
  );
  if (!totals) {
    throw new Error(`LeagueMaster did not provide match totals for ${player.player_name}.`);
  }

  let gamesWon = 0;
  const matches = [];
  for (const row of html.matchAll(/<tr\b[^>]*>([\s\S]*?)<\/tr>/gi)) {
    const cells = [...row[1].matchAll(/<td\b[^>]*>([\s\S]*?)<\/td>/gi)];
    if (cells.length < 7) continue;

    const fixtureLink = cells[3][1].match(
      /href=["']([^"']*showmatch\?[^"']*)["']/i,
    );
    if (!fixtureLink) continue;
    const fixtureUrl = new URL(
      decodeHtml(fixtureLink[1]),
      "https://hampshiresquash.leaguemaster.co.uk",
    );
    const fixtureId = fixtureUrl.searchParams.get("fixtureid");
    if (!fixtureId || !/^\d+$/.test(fixtureId)) {
      throw new Error(`LeagueMaster returned an invalid fixture for ${player.player_name}.`);
    }

    const dateParts = textContent(cells[0][1]).match(
      /^(\d{1,2})\/(\d{1,2})\/(\d{4})$/,
    );
    const divisionName = textContent(cells[2][1]);
    const divisionNumber = divisionName.match(/\bDivision\s+(\d+)\b/i);
    const stringPosition = textContent(cells[4][1]).match(/^\d+$/);
    const opponentName =
      textContent(cells[5][1]) || "Opponent unavailable";
    if (!dateParts || !divisionName || !stringPosition) {
      throw new Error(`LeagueMaster returned incomplete match details for ${player.player_name} (fixture ${fixtureId}).`);
    }
    const [, day, month, year] = dateParts;
    const date = new Date(Date.UTC(Number(year), Number(month) - 1, Number(day)));
    if (
      date.getUTCFullYear() !== Number(year) ||
      date.getUTCMonth() !== Number(month) - 1 ||
      date.getUTCDate() !== Number(day)
    ) {
      throw new Error(
        `LeagueMaster returned an invalid match date for ${player.player_name} (fixture ${fixtureId}).`,
      );
    }
    const result = textContent(cells[6][1]);
    const resultParts = result.match(/\b(won|lost|drew|draw)\s+(\d+)\s*-\s*(\d+)/i);
    const normalizedResult = resultParts
      ? resultParts[1].toLowerCase().startsWith("won")
        ? "Won"
        : resultParts[1].toLowerCase().startsWith("lost")
          ? "Lost"
          : "Draw"
      : null;
    const matchGamesWon = resultParts ? Number(resultParts[2]) : null;
    const matchGamesLost = resultParts ? Number(resultParts[3]) : null;
    if (matchGamesWon !== null) gamesWon += matchGamesWon;

    matches.push({
      fixture_id: fixtureId,
      played_on: `${year}-${month.padStart(2, "0")}-${day.padStart(2, "0")}`,
      opponent_name: opponentName,
      division_name: divisionName,
      division_number: divisionNumber ? Number(divisionNumber[1]) : null,
      string_position: Number(stringPosition[0]),
      result: normalizedResult,
      games_won: matchGamesWon,
      games_lost: matchGamesLost,
    });
  }

  if (matches.length !== Number(totals[1])) {
    throw new Error(
      `LeagueMaster listed ${totals[1]} matches for ${player.player_name} but provided details for ${matches.length}.`,
    );
  }

  return {
    ...player,
    matches_played: Number(totals[1]),
    matches_won: Number(totals[2]),
    games_won: gamesWon,
    matches,
    fixture_ids: [...new Set(matches.map((match) => match.fixture_id))],
  };
}

export function parseTeamMatchTeams(html) {
  const readTeamNumber = (label) => {
    const escapedLabel = label.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const teamName = html.match(
      new RegExp(
        `<th\\b[^>]*>\\s*${escapedLabel}:?\\s*<\\/th>\\s*<td\\b[^>]*>([\\s\\S]*?)<\\/td>`,
        "i",
      ),
    )?.[1];
    const name = textContent(teamName || "");
    if (!name) return null;
    const match = name.match(/(\d+)\s*$/);
    return match ? Number(match[1]) : 1;
  };
  const homeTeam = readTeamNumber("Home Team");
  const awayTeam = readTeamNumber("Away Team");
  if (homeTeam === null && awayTeam === null) {
    throw new Error("LeagueMaster fixture did not identify either team.");
  }

  const homePlayerIds = new Set();
  const awayPlayerIds = new Set();
  const readTeamName = (label) => {
    const escapedLabel = label.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const teamName = html.match(
      new RegExp(
        `<th\\b[^>]*>\\s*${escapedLabel}:?\\s*<\\/th>\\s*<td\\b[^>]*>([\\s\\S]*?)<\\/td>`,
        "i",
      ),
    )?.[1];
    return textContent(teamName || "");
  };
  const homeTeamName = readTeamName("Home Team");
  const awayTeamName = readTeamName("Away Team");
  const playerCells = [
    [1, homePlayerIds],
    [3, awayPlayerIds],
  ];
  for (const row of html.matchAll(/<tr\b[^>]*>([\s\S]*?)<\/tr>/gi)) {
    const cells = [...row[1].matchAll(/<td\b[^>]*>([\s\S]*?)<\/td>/gi)];
    if (cells.length < 4) continue;
    for (const [cellIndex, teamPlayers] of playerCells) {
      const playerLink = cells[cellIndex][1].match(
        /href=["']([^"']*showplayer\?[^"']*)["']/i,
      );
      if (!playerLink) continue;
      const playerUrl = new URL(
        decodeHtml(playerLink[1]),
        "https://hampshiresquash.leaguemaster.co.uk",
      );
      const playerId = playerUrl.searchParams.get("playerid");
      if (playerId && /^\d+$/.test(playerId)) teamPlayers.add(playerId);
    }
  }

  return {
    homeTeam,
    awayTeam,
    homeTeamName,
    awayTeamName,
    homePlayerIds: [...homePlayerIds],
    awayPlayerIds: [...awayPlayerIds],
  };
}
