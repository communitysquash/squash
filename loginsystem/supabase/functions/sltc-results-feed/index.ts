import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// SquashLevels results feed for SLTC matches (from Sep 2026).
//
// SquashLevels pulls this endpoint (optionally ?days=N, kept
// for compatibility): it returns only pending export-queue
// rows (173) — checked results waiting to go — and marks
// them exported once this response is built, so each fixture
// is sent once. Corrections re-pend the fixture and are
// picked up on the next pull. While the queue is paused by
// an admin, the feed returns nothing.
// Auth: bearer token (or ?key=) that we define and share with
// SquashLevels. Set the SQUASHLEVELS_FEED_TOKEN secret in the
// Supabase dashboard (Edge Function secrets) before giving
// the URL to SquashLevels; the service-role key is provided
// automatically by Supabase.
//
// Deploy: paste this whole file into a new Edge Function named
// "sltc-results-feed" in the Supabase dashboard. Optionally
// disable JWT verification for this function in its settings
// (our own token check below is the authentication).

const SOURCE = "thesquashcommunity";
const COUNTY = "Hampshire";
const HEADER =
  "Date,Time,Player1,ID1,ESM1,Club1,Category1,Sex1,Privacy1,Player2,ID2,ESM2,Club2,Category2,Sex2,Privacy2,Results,Matchtype,FixtureID";

function csvField(value) {
  const text = value === null || value === undefined ? "" : String(value);
  return /[",\n\r]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

function timingSafeEqual(left, right) {
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let index = 0; index < left.length; index += 1) {
    diff |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return diff === 0;
}

function jsonResponse(body, status) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

Deno.serve(async (request) => {
  if (request.method !== "GET") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  const expectedToken = Deno.env.get("SQUASHLEVELS_FEED_TOKEN") || "";
  if (!expectedToken) {
    console.error("SquashLevels feed token is not configured.");
    return jsonResponse({ error: "Feed is not configured" }, 503);
  }

  const url = new URL(request.url);
  const authorization = request.headers.get("Authorization") || "";
  const bearer = authorization.toLowerCase().startsWith("bearer ")
    ? authorization.slice(7).trim()
    : "";
  const provided = bearer || url.searchParams.get("key") || "";
  if (!provided || !timingSafeEqual(provided, expectedToken)) {
    return jsonResponse({ error: "Unauthorized" }, 401);
  }

  const daysRaw = Number.parseInt(url.searchParams.get("days") || "3", 10);
  const days = Number.isFinite(daysRaw)
    ? Math.min(3650, Math.max(1, daysRaw))
    : 3;

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    console.error("SquashLevels feed is missing Supabase configuration.");
    return jsonResponse({ error: "Feed is not configured" }, 503);
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data, error } = await supabase.rpc("community_sltc_results_feed", {
    days_count: days,
  });
  if (error) {
    console.error("SquashLevels feed query failed:", error.message);
    return jsonResponse({ error: "Feed query failed" }, 500);
  }

  const lines = (data || []).map((row) =>
    [
      row.match_date,
      row.match_time,
      row.player1_name,
      row.player1_id,
      "",
      row.club1 || "",
      "",
      "",
      row.player1_privacy ? "true" : "false",
      row.player2_name,
      row.player2_id,
      "",
      row.club2 || "",
      "",
      "",
      row.player2_privacy ? "true" : "false",
      row.results,
      row.matchtype,
      row.fixture_id,
    ]
      .map(csvField)
      .join(","),
  );

  // The feed only ever sends pending queue rows (173): once
  // this response is built, mark them exported so later pulls
  // never resend them. Corrections re-pend the fixture.
  const fixtureIds = (data || []).map((row) => row.fixture_id);
  if (fixtureIds.length) {
    const { error: markError } = await supabase.rpc(
      "community_admin_mark_sltc_exported",
      { fixture_ids: fixtureIds },
    );
    if (markError) {
      console.error(
        "SquashLevels feed export marking failed:",
        markError.message,
      );
    }
  }

  const body = `source=${SOURCE}\ncounty=${COUNTY}\n${HEADER}\n${lines.join("\n")}${lines.length ? "\n" : ""}`;
  return new Response(body, {
    headers: {
      "Content-Type": "text/csv; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
});
