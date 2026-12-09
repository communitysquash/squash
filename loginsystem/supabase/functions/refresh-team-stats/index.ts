import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  parseTeamMatchTeams,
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
const playerRequestConcurrency = 5;

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

async function fetchLeagueMasterPage(url: string) {
  const response = await fetch(url, {
    headers: { "User-Agent": "TheSquashCommunityStats/1.0" },
    signal: AbortSignal.timeout(20000),
  });
  if (!response.ok) {
    throw new Error(`LeagueMaster returned HTTP ${response.status}.`);
  }

  const bytes = new Uint8Array(await response.arrayBuffer());
  if (bytes.length > 5_000_000) {
    throw new Error("LeagueMaster returned a page larger than the allowed limit.");
  }
  return new TextDecoder("windows-1252").decode(bytes);
}

async function loadPlayerStats(player: {
  source_player_id: string;
  competition_id: string;
  player_name: string;
  player_key: string;
}) {
  const url = new URL("showplayer", leagueMasterBase);
  url.searchParams.set("playerid", player.source_player_id);
  url.searchParams.set("compid", player.competition_id);
  const html = await fetchLeagueMasterPage(url.href);
  return parseTeamPlayerStats(html, player);
}

async function loadFixtureTeams(fixtureId: string) {
  const url = new URL("showmatch", leagueMasterBase);
  url.searchParams.set("fixtureid", fixtureId);
  url.searchParams.set("playerid", "0");
  const html = await fetchLeagueMasterPage(url.href);
  return parseTeamMatchTeams(html);
}

async function scrapeCurrentSeason() {
  const playerListHtml = await fetchLeagueMasterPage(playerListUrl);
  const { season, players } = parseTeamPlayerList(playerListHtml);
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
        results[index] = await loadPlayerStats(players[index]);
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
        fixtures.set(fixtureId, await loadFixtureTeams(fixtureId));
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

  return { season, results: teamRows, matchRows };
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
    const { season, results, matchRows } = await scrapeCurrentSeason();
    const { data: savedCount, error: saveError } = await userClient.rpc(
      "admin_replace_team_stats",
      {
        target_season: season,
        team_rows: results,
        match_rows: matchRows,
      },
    );
    if (saveError) {
      console.error("Team stats database update failed:", saveError.message);
      return jsonResponse(
        {
          error: `Scrape succeeded, but Supabase could not save the team results: ${saveError.message}`,
          code: saveError.code,
        },
        500,
      );
    }

    return jsonResponse({
      season,
      playerCount: savedCount,
      matchCount: matchRows.length,
    });
  } catch (error) {
    const message =
      error instanceof Error ? error.message : "The LeagueMaster scrape failed.";
    console.error("Team stats refresh failed:", message);
    return jsonResponse({ error: message }, 502);
  }
});
