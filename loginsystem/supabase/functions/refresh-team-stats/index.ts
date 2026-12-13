import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// Team-stats parsing is inlined below (verbatim from
// _shared/team-stats-parser.js) so this function can be deployed
// on its own from the Supabase dashboard, which cannot easily edit
// the shared file. Keep both copies in step if the parser changes.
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


const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const leagueMasterBase =
  "https://hampshiresquash.leaguemaster.co.uk/cgi-county/icounty.exe/";
const clubs = [
  { clubId: "lee", label: "Lee-On-Solent", leagueMasterClubId: 4 },
  { clubId: "abshot", label: "Abshot", leagueMasterClubId: 9 },
] as const;
type ClubConfig = (typeof clubs)[number];

function playerListUrl(club: ClubConfig) {
  return `${leagueMasterBase}showplayerslist?clubid=${club.leagueMasterClubId}&st=1`;
}
function ladiesNominationsUrl(club: ClubConfig) {
  return `${leagueMasterBase}showclubnoms?clubid=${club.leagueMasterClubId}&compid=4&nomperiod=1`;
}
const leagueMasterHomeUrl = `${leagueMasterBase}showhome?`;
const playerRequestConcurrency = 5;

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

class LeagueMasterSession {
  private readonly cookies = new Map<string, string>();

  private saveCookies(response: Response) {
    const cookieHeaders = response.headers.getSetCookie();
    for (const cookie of cookieHeaders) {
      const [pair, ...attributes] = cookie.split(";");
      const separator = pair.indexOf("=");
      if (separator < 1) continue;
      const name = pair.slice(0, separator).trim();
      const value = pair.slice(separator + 1).trim();
      const maxAge = attributes.find((attribute) =>
        attribute.trim().toLowerCase().startsWith("max-age=")
      );
      if (!value || maxAge?.trim().toLowerCase() === "max-age=0") {
        this.cookies.delete(name);
      } else {
        this.cookies.set(name, value);
      }
    }
  }

  async fetchPage(url: string) {
    let requestUrl = new URL(url);
    for (let redirectCount = 0; redirectCount <= 5; redirectCount += 1) {
      const headers = new Headers({
        "User-Agent": "TheSquashCommunityStats/1.0",
      });
      if (requestUrl.origin === new URL(leagueMasterBase).origin && this.cookies.size) {
        headers.set(
          "Cookie",
          [...this.cookies].map(([name, value]) => `${name}=${value}`).join("; "),
        );
      }
      const response = await fetch(requestUrl, {
        headers,
        redirect: "manual",
        signal: AbortSignal.timeout(20000),
      });
      this.saveCookies(response);
      if (response.status >= 300 && response.status < 400) {
        const location = response.headers.get("location");
        if (!location) {
          throw new Error("LeagueMaster redirected without providing a destination.");
        }
        requestUrl = new URL(location, requestUrl);
        continue;
      }
      if (!response.ok) {
        throw new Error(`LeagueMaster returned HTTP ${response.status}.`);
      }

      const bytes = new Uint8Array(await response.arrayBuffer());
      if (bytes.length > 5_000_000) {
        throw new Error("LeagueMaster returned a page larger than the allowed limit.");
      }
      return new TextDecoder("windows-1252").decode(bytes);
    }
    throw new Error("LeagueMaster redirected too many times.");
  }

  async selectCompetition(competitionId: number) {
    await this.fetchPage(leagueMasterHomeUrl);
    await this.fetchPage(
      `${leagueMasterBase}changecompetition?compid=${competitionId}`,
    );
  }
}

async function loadPlayerStats(session: LeagueMasterSession, player: {
  source_player_id: string;
  competition_id: string;
  player_name: string;
  player_key: string;
}) {
  const url = new URL("showplayer", leagueMasterBase);
  url.searchParams.set("playerid", player.source_player_id);
  url.searchParams.set("compid", player.competition_id);
  const html = await session.fetchPage(url.href);
  return parseTeamPlayerStats(html, player);
}

async function loadFixtureTeams(session: LeagueMasterSession, fixtureId: string) {
  const url = new URL("showmatch", leagueMasterBase);
  url.searchParams.set("fixtureid", fixtureId);
  url.searchParams.set("playerid", "0");
  const html = await session.fetchPage(url.href);
  return parseTeamMatchTeams(html);
}

async function scrapeCompetition(
  club: ClubConfig,
  competition: "main" | "ladies",
  playerSourceUrl: string,
) {
  const session = new LeagueMasterSession();
  await session.selectCompetition(competition === "main" ? 1 : 4);
  const playerSourceHtml = await session.fetchPage(playerSourceUrl);
  const { season, players } = competition === "main"
    ? parseTeamPlayerList(playerSourceHtml, {
      minMatchesPlayed: club.clubId === "abshot" ? 1 : 0,
    })
    : parseTeamNominations(playerSourceHtml, "Ladies");
  const results: ReturnType<typeof parseTeamPlayerStats>[] = new Array(
    players.length,
  );
  let nextPlayer = 0;
  const workers = Array.from(
    { length: Math.min(playerRequestConcurrency, players.length) },
    async () => {
      while (nextPlayer < players.length) {
        const index = nextPlayer;
        nextPlayer += 1;
        results[index] = await loadPlayerStats(session, players[index]);
      }
    },
  );
  await Promise.all(workers);

  const fixtureIds = [...new Set(results.flatMap((result) => result.fixture_ids))];
  const fixtures = new Map<string, Awaited<ReturnType<typeof loadFixtureTeams>>>();
  let nextFixture = 0;
  const fixtureWorkers = Array.from(
    { length: Math.min(playerRequestConcurrency, fixtureIds.length) },
    async () => {
      while (nextFixture < fixtureIds.length) {
        const index = nextFixture;
        nextFixture += 1;
        const fixtureId = fixtureIds[index];
        fixtures.set(fixtureId, await loadFixtureTeams(session, fixtureId));
      }
    },
  );
  await Promise.all(fixtureWorkers);

  const teamRows = [];
  const matchRows = [];
  for (const result of results) {
    let highestTeam: number | null = null;
    for (const fixtureId of result.fixture_ids) {
      const fixture = fixtures.get(fixtureId);
      const homePlayer = fixture?.homePlayerIds.includes(result.source_player_id);
      const awayPlayer = fixture?.awayPlayerIds.includes(result.source_player_id);
      if (!homePlayer && !awayPlayer) {
        throw new Error(
          `LeagueMaster did not match ${result.player_name} to fixture ${fixtureId}.`,
        );
      }
      const team = homePlayer ? fixture?.homeTeam : fixture?.awayTeam;
      if (team != null) {
        highestTeam = highestTeam === null ? team : Math.min(highestTeam, team);
      }
    }
    if (result.matches_played > 0 && highestTeam === null) {
      throw new Error(
        `LeagueMaster did not identify a ${club.label} team for ${result.player_name}.`,
      );
    }
    for (const match of result.matches) {
      const fixture = fixtures.get(match.fixture_id);
      const isHome = fixture?.homePlayerIds.includes(result.source_player_id);
      const isAway = fixture?.awayPlayerIds.includes(result.source_player_id);
      if (!fixture || (!isHome && !isAway)) {
        throw new Error(
          `LeagueMaster did not match ${result.player_name} to fixture ${match.fixture_id}.`,
        );
      }
      matchRows.push({
        ...match,
        club_id: club.clubId,
        source_player_id: result.source_player_id,
        team_number: isHome ? fixture.homeTeam : fixture.awayTeam,
        opponent_team_number: isHome ? fixture.awayTeam : fixture.homeTeam,
        team_name: isHome ? fixture.homeTeamName : fixture.awayTeamName,
        opponent_team_name: isHome
          ? fixture.awayTeamName
          : fixture.homeTeamName,
      });
    }

    const { fixture_ids: _fixtureIds, matches: _matches, ...teamRow } = result;
    teamRows.push({ ...teamRow, club_id: club.clubId, highest_team: highestTeam });
  }

  return {
    club_id: club.clubId,
    competition,
    season,
    results: teamRows,
    matchRows,
  };
}

async function scrapeCurrentSeason() {
  const lee = clubs[0];
  const abshot = clubs[1];
  const competitionRequests = [
    { club: lee, competition: "main" as const, promise: scrapeCompetition(lee, "main", playerListUrl(lee)) },
    { club: lee, competition: "ladies" as const, promise: scrapeCompetition(lee, "ladies", ladiesNominationsUrl(lee)) },
    { club: abshot, competition: "main" as const, promise: scrapeCompetition(abshot, "main", playerListUrl(abshot)) },
  ];
  const attempts = await Promise.allSettled(
    competitionRequests.map((request) => request.promise),
  );
  const scraped: Awaited<ReturnType<typeof scrapeCompetition>>[] = [];
  const failures: { competition: string; message: string }[] = [];
  attempts.forEach((attempt, index) => {
    if (attempt.status === "fulfilled") {
      scraped.push(attempt.value);
      return;
    }
    const message = attempt.reason instanceof Error
      ? attempt.reason.message
      : String(attempt.reason);
    failures.push({
      competition: `${competitionRequests[index].club.label} ${competitionRequests[index].competition}`,
      message,
    });
  });
  return { scraped, failures };
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const authorization = request.headers.get("Authorization");
  if (!supabaseUrl || !anonKey) {
    console.error("Team stats function is missing Supabase configuration.");
    return jsonResponse({ error: "Team stats service is not configured" }, 503);
  }
  if (!authorization) {
    return jsonResponse({ error: "Authentication required" }, 401);
  }

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser();
  if (userError || !userData.user) {
    return jsonResponse({ error: "Authentication required" }, 401);
  }

  const { data: isAdmin, error: adminCheckError } =
    await userClient.rpc("is_member_admin");
  if (adminCheckError) {
    console.error(
      "Team stats administrator check failed:",
      adminCheckError.message,
    );
    return jsonResponse(
      {
        error: `Administrator access could not be verified: ${adminCheckError.message}`,
        code: adminCheckError.code,
      },
      500,
    );
  }
  if (isAdmin !== true) {
    return jsonResponse({ error: "Administrator access required" }, 403);
  }

  try {
    const { scraped: competitions, failures: scrapeFailures } =
      await scrapeCurrentSeason();
    if (competitions.length === 0) {
      return jsonResponse(
        {
          error: scrapeFailures
            .map((failure) => `${failure.competition}: ${failure.message}`)
            .join("; "),
          saved: [],
        },
        502,
      );
    }
    const saved = [];
    for (const result of competitions) {
      const { data: savedCount, error: saveError } = await userClient.rpc(
        "admin_replace_team_stats_for_competition",
        {
          target_club_id: result.club_id,
          target_competition: result.competition,
          target_season: result.season,
          team_rows: result.results,
          match_rows: result.matchRows,
        },
      );
      if (saveError) {
        console.error(
          `${result.competition} team stats database update failed:`,
          saveError.message,
        );
        return jsonResponse(
          {
            error: `${result.competition} scrape succeeded, but Supabase could not save the team results: ${saveError.message}`,
            code: saveError.code,
            saved,
          },
          500,
        );
      }
      saved.push({
        club_id: result.club_id,
        competition: result.competition,
        season: result.season,
        playerCount: savedCount,
        matchCount: result.matchRows.length,
      });
    }

    const { error: pointsError } = await userClient.rpc(
      "admin_recalculate_community_points",
    );
    if (pointsError) {
      console.error(
        "Community Points recalculation after team refresh failed:",
        pointsError.message,
      );
      return jsonResponse(
        {
          error: `Team results were saved, but Community Points could not be recalculated: ${pointsError.message}`,
          code: pointsError.code,
          saved,
        },
        500,
      );
    }

    if (scrapeFailures.length > 0) {
      return jsonResponse(
        {
          error: scrapeFailures
            .map((failure) => `${failure.competition}: ${failure.message}`)
            .join("; "),
          saved,
        },
        502,
      );
    }
    return jsonResponse({ competitions: saved });
  } catch (error) {
    const message =
      error instanceof Error ? error.message : "The LeagueMaster scrape failed.";
    console.error("Team stats refresh failed:", message);
    return jsonResponse({ error: message }, 502);
  }
});
