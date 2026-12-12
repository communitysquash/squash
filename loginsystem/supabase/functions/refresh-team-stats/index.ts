import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  parseTeamMatchTeams,
  parseTeamNominations,
  parseTeamPlayerList,
  parseTeamPlayerStats,
} from "../_shared/team-stats-parser.js";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const leagueMasterBase =
  "https://hampshiresquash.leaguemaster.co.uk/cgi-county/icounty.exe/";
const playerListUrl = `${leagueMasterBase}showplayerslist?clubid=4&st=1`;
const ladiesNominationsUrl =
  `${leagueMasterBase}showclubnoms?clubid=4&compid=4&nomperiod=1`;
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
  competition: "main" | "ladies",
  playerSourceUrl: string,
) {
  const session = new LeagueMasterSession();
  await session.selectCompetition(competition === "main" ? 1 : 4);
  const playerSourceHtml = await session.fetchPage(playerSourceUrl);
  const { season, players } = competition === "main"
    ? parseTeamPlayerList(playerSourceHtml)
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
        `LeagueMaster did not identify a Lee-On-Solent team for ${result.player_name}.`,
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
    teamRows.push({ ...teamRow, highest_team: highestTeam });
  }

  return {
    competition,
    season,
    results: teamRows,
    matchRows,
  };
}

async function scrapeCurrentSeason() {
  const competitionRequests = [
    { competition: "main" as const, promise: scrapeCompetition("main", playerListUrl) },
    { competition: "ladies" as const, promise: scrapeCompetition("ladies", ladiesNominationsUrl) },
  ];
  const attempts = await Promise.allSettled(
    competitionRequests.map((request) => request.promise),
  );
  const scraped: Awaited<ReturnType<typeof scrapeCompetition>>[] = [];
  const failures: { competition: "main" | "ladies"; message: string }[] = [];
  attempts.forEach((attempt, index) => {
    if (attempt.status === "fulfilled") {
      scraped.push(attempt.value);
      return;
    }
    const message = attempt.reason instanceof Error
      ? attempt.reason.message
      : String(attempt.reason);
    failures.push({
      competition: competitionRequests[index].competition,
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
