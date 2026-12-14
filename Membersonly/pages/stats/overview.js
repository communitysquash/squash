import {
  competitionName,
  competitionPointsLabel,
} from "../competition-points.js";

const activityFetchSize = 101;

const overviewState = {
  rawRows: [],
  displayRows: [],
  totalCount: 0,
  hasMore: false,
  loading: false,
  summary: null,
  playerKeysByName: new Map(),
  clubs: [],
  viewerClubs: [],
  friendKeys: null,
  filters: { search: "", club: "all", friendsOnly: false },
};

export function resetStatsOverview() {
  overviewState.rawRows = [];
  overviewState.displayRows = [];
  overviewState.totalCount = 0;
  overviewState.hasMore = false;
  overviewState.loading = false;
  overviewState.playerKeysByName = new Map();
  overviewState.clubs = [];
  overviewState.viewerClubs = [];
  overviewState.friendKeys = null;
  overviewState.filters = { search: "", club: "all", friendsOnly: false };
}

function playerProfileLink(name, playerKey) {
  const safeName = escapeHtml(name);
  if (!playerKey || name === "Anonymous player") return safeName;
  return `<a class="stats-player-link" href="#player-profile" data-player-profile-key="${escapeHtml(playerKey)}">${safeName}</a>`;
}

function normalizePlayerName(value) {
  return String(value || "")
    .trim()
    .toLowerCase()
    .replace(/\s+/g, " ");
}

function opponentProfileLink(name, fallbackKey) {
  const displayName = String(name || "").trim();
  if (!displayName) return "";
  const playerKey =
    overviewState.playerKeysByName.get(normalizePlayerName(displayName)) ||
    fallbackKey;
  if (!playerKey) return escapeHtml(displayName);
  return `<a class="stats-player-link" href="#player-profile" data-player-profile-key="${escapeHtml(playerKey)}">${escapeHtml(displayName)}</a>`;
}

function clubIdFromTeamName(teamName) {
  const normalized = normalizePlayerName(teamName);
  if (!normalized) return null;
  const matches = overviewState.clubs
    .filter((club) => club.club_id !== "general")
    .filter((club) =>
      normalized.startsWith(normalizePlayerName(club.display_name)),
    )
    .sort(
      (left, right) => right.display_name.length - left.display_name.length,
    );
  if (matches.length) return matches[0].club_id;
  if (normalized.startsWith("abshot")) return "abshot";
  if (normalized.startsWith("alverstoke")) return "alverstoke";
  if (normalized.startsWith("lee")) return "lee";
  return null;
}

function seasonStartYear(season) {
  const match = String(season || "").match(/^(\d{4})\//);
  return match ? Number(match[1]) : null;
}

// Clubs a row belongs to, for the club filter: the player's own club tags
// (every club bucket they have scored points in), as returned on the row.
// Older rows without player_clubs fall back to the match team names.
function rowClubIds(item) {
  if (Array.isArray(item.player_clubs)) {
    return new Set(item.player_clubs);
  }
  const ids = new Set();
  const addFromMatch = (match) => {
    const clubId = clubIdFromTeamName(match?.team_name);
    if (clubId) ids.add(clubId);
  };
  (item.events || []).forEach((event) => {
    if (event.club_id && event.club_id !== "general") {
      ids.add(event.club_id);
      return;
    }
    if (event.sourceMatch) {
      addFromMatch(event.sourceMatch);
      return;
    }
    if (Array.isArray(event.matches) && event.matches.length) {
      event.matches.forEach(addFromMatch);
      return;
    }
    if (event.kind === "points") {
      if (event.competition === "peteroberts") {
        const year = seasonStartYear(event.season);
        if (year !== null && year < 2022) ids.add("alverstoke");
      } else if (
        [
          "juniorclubnight",
          "racketballclubnight",
          "boxleagues",
          "generationcup",
        ].includes(event.competition)
      ) {
        ids.add("lee");
      }
    }
  });
  return ids;
}

function isFilterActive() {
  const { search, club, friendsOnly } = overviewState.filters;
  return Boolean(search.trim() || club !== "all" || friendsOnly);
}

function rowSearchText(item) {
  const parts = [
    item.player_name,
    item.player_key,
    item.created_at,
    item.gained ? "Community Points gained" : "",
    item.leveledUp ? "Level up" : "",
    (item.player_clubs || [])
      .map((clubId) => {
        const club = overviewState.clubs.find((entry) => entry.club_id === clubId);
        return `${clubId} ${club?.display_name || ""}`;
      })
      .join(" "),
    item.events?.some((event) => event.sourceMatch)
      ? "Hampshire League Match Team Match Played"
      : "",
  ];
  (item.events || []).forEach((event) => {
    const club = overviewState.clubs.find((entry) => entry.club_id === event.club_id);
    parts.push(
      event.kind,
      event.competition,
      competitionName(event.competition),
      event.season,
      event.club_id,
      club?.display_name,
      event.title,
      event.points_gained,
    );
    const matches = [
      event.sourceMatch,
      ...(Array.isArray(event.matches) ? event.matches : []),
    ].filter(Boolean);
    matches.forEach((match) => {
      parts.push(
        match.team_name,
        match.opponent_name,
        match.opponent_team_name,
        match.division_name,
        match.result,
        match.played_on,
      );
    });
  });
  return parts.join(" ").toLowerCase();
}

function rowMatchesFilters(item) {
  const { search, club, friendsOnly } = overviewState.filters;
  if (club === "mine") {
    const ids = rowClubIds(item);
    if (!overviewState.viewerClubs.some((id) => ids.has(id))) return false;
  } else if (club !== "all" && !rowClubIds(item).has(club)) {
    return false;
  }
  if (friendsOnly && !overviewState.friendKeys?.has(item.player_key)) {
    return false;
  }
  const term = search.trim().toLowerCase();
  return !term || rowSearchText(item).includes(term);
}

function filteredDisplayRows() {
  return overviewState.displayRows.filter(rowMatchesFilters);
}

function escapeHtml(value) {
  return String(value ?? "").replace(/[&<>"']/g, (character) => {
    const entities = {
      "&": "&amp;",
      "<": "&lt;",
      ">": "&gt;",
      '"': "&quot;",
      "'": "&#39;",
    };
    return entities[character];
  });
}

function formatPoints(value) {
  const points = Number(value ?? 0);
  return Number.isFinite(points) ? points.toLocaleString() : "0";
}

// Larger Community Points gains get a stronger highlight so a big award stands
// out at a glance.
const communityPointsTiers = [
  { threshold: 500, className: "is-major" },
  { threshold: 100, className: "is-significant" },
  { threshold: 50, className: "is-appealing" },
  { threshold: 10, className: "is-minor" },
];

function communityPointsValue(points) {
  const value = Number(points ?? 0);
  const safeValue = Number.isFinite(value) ? value : 0;
  const tier = communityPointsTiers.find(
    (entry) => safeValue >= entry.threshold,
  );
  return `<strong class="stats-activity-points ${tier ? tier.className : "is-basic"}">+${formatPoints(safeValue)}</strong>`;
}

function formatNumber(value) {
  const number = Number(value);
  return Number.isFinite(number) ? number.toLocaleString() : "—";
}

function formatTeamMatch(match) {
  const date = new Date(`${match.played_on}T00:00:00`);
  const dateLabel = Number.isNaN(date.getTime())
    ? String(match.played_on || "Date unavailable")
    : date.toLocaleDateString([], { dateStyle: "medium" });
  const division = match.division_name || (
    match.division_number ? `Division ${match.division_number}` : "Division unavailable"
  );
  const gameScore =
    match.games_won !== null && match.games_won !== undefined &&
    match.games_lost !== null && match.games_lost !== undefined
      ? ` · ${formatPoints(match.games_won)}–${formatPoints(match.games_lost)}`
      : "";
  const result = match.result ? `${match.result}${gameScore}` : "Result pending";
  return `${dateLabel} · ${match.team_name || `Team ${match.team_number}`} vs ${match.opponent_team_name || "opponents"} · ${match.opponent_name || "Opponent unavailable"} · ${division} · String ${formatNumber(match.string_position)} · ${result}`;
}

const teamCompetitionLabels = {
  teams: "Main team results",
  ladies_teams: "Ladies team results",
  racketball_teams: "Racketball team results",
};

function teamQualifier(competitionId) {
  if (competitionId === "ladies_teams") return "Ladies";
  if (competitionId === "racketball_teams") return "Racketball";
  return "";
}

function teamClubName(match) {
  const raw = String(match?.team_name ?? "").trim();
  return raw.replace(/\s+\d+$/, "").trim() || raw;
}

// The Change column stays short; the Event column carries the club and
// team details for the match.
function teamMatchLabel() {
  return "Team Match Played";
}

function teamEventTitle(event, matches) {
  const clubs = [];
  matches.forEach((match) => {
    const club = teamClubName(match);
    if (club && !clubs.includes(club)) clubs.push(club);
  });
  if (!clubs.length) {
    return teamCompetitionLabels[event.competition] || "Team results";
  }
  const qualifier = teamQualifier(event.competition);
  return `${clubs.join(" & ")}${qualifier ? ` ${qualifier}` : ""} Teams`;
}

async function loadColumn(supabase, view, select) {
  const rows = [];
  const pageSize = 1000;
  for (let offset = 0; ; offset += pageSize) {
    const { data, error } = await supabase
      .from(view)
      .select(select)
      .range(offset, offset + pageSize - 1);
    if (error) throw error;
    rows.push(...(data || []));
    if (!data || data.length < pageSize) break;
  }
  return rows;
}

async function loadPlayerKeysByName(supabase) {
  const rows = await loadColumn(
    supabase,
    "member_leaderboard",
    "player_key, player_name",
  );
  const keys = new Map();
  rows.forEach((row) => {
    if (!row.player_key || !row.player_name) return;
    if (row.player_name === "Anonymous player") return;
    const name = normalizePlayerName(row.player_name);
    if (!name || keys.has(name)) return;
    keys.set(name, row.player_key);
  });
  return keys;
}

const clubFilterOrder = { lee: 0, abshot: 1, alverstoke: 2, general: 3 };

async function loadClubs(supabase) {
  const { data, error } = await supabase
    .from("clubs")
    .select("club_id, display_name");
  if (error) throw error;
  return (data || [])
    .filter((club) => club.club_id && club.display_name && club.club_id !== "general")
    .sort((left, right) => {
      const leftOrder = clubFilterOrder[left.club_id] ?? 99;
      const rightOrder = clubFilterOrder[right.club_id] ?? 99;
      return (
        leftOrder - rightOrder ||
        left.display_name.localeCompare(right.display_name)
      );
    });
}

async function loadFriendKeys(supabase) {
  const { data, error } = await supabase.rpc("community_list_friends");
  if (error) throw error;
  return new Set(
    (data?.friends || [])
      .filter((friend) => friend.profile_available && friend.player_key)
      .map((friend) => friend.player_key),
  );
}

// The signed-in player's own club tags: every club bucket they have
// scored points in, the same tags the profile Clubs box shows.
async function loadViewerClubs(supabase) {
  const { data: authData, error: authError } = await supabase.auth.getUser();
  if (authError || !authData?.user) return [];
  const { data: profile, error: profileError } = await supabase
    .from("member_profiles")
    .select("player_key")
    .eq("user_id", authData.user.id)
    .maybeSingle();
  if (profileError) throw profileError;
  if (!profile?.player_key) return [];

  const { data: rows, error } = await supabase
    .from("member_competition_stats")
    .select("club_id, points")
    .eq("player_key", profile.player_key);
  if (error) throw error;

  const pointsByClub = new Map();
  (rows || []).forEach((row) => {
    const points = Number(row.points);
    if (!row.club_id || row.club_id === "general" || !Number.isFinite(points)) {
      return;
    }
    pointsByClub.set(row.club_id, (pointsByClub.get(row.club_id) || 0) + points);
  });
  return [...pointsByClub.entries()]
    .filter(([, points]) => points > 0)
    .map(([clubId]) => clubId)
    .sort(
      (left, right) =>
        (clubFilterOrder[left] ?? 99) - (clubFilterOrder[right] ?? 99),
    );
}

async function loadSummary(supabase) {
  const [statsRows, playersResult] = await Promise.all([
    loadColumn(supabase, "member_competition_stats", "competition_id"),
    supabase
      .from("member_leaderboard")
      .select("*", { count: "exact", head: true }),
  ]);
  if (playersResult.error) throw playersResult.error;
  const competitionRows = statsRows.filter(
    (row) => row.competition_id !== "titles",
  );
  return {
    results: competitionRows.length,
    competitions: new Set(competitionRows.map((row) => row.competition_id)).size,
    players: Number(playersResult.count) || 0,
  };
}

function cleanEvents(item) {
  if (Array.isArray(item.events)) {
    return item.events.filter(
      (entry) => entry && typeof entry === "object",
    );
  }
  const entries = Array.isArray(item.changed_competitions)
    ? item.changed_competitions
    : [];
  return entries.flatMap((entry) => {
    if (!entry || typeof entry !== "object") return [];
    if (Array.isArray(entry.team_matches) && entry.team_matches.length) {
      return [{
        kind: "team",
        competition: entry.competition,
        season: entry.season,
        matches: entry.team_matches,
      }];
    }
    if (entry.title_id || entry.title) {
      return [{
        kind: "title",
        title_id: entry.title_id,
        title: entry.title,
        rank: entry.rank,
        points_gained: entry.points_gained,
      }];
    }
    const points = Number(entry.points_gained);
    if (Number.isFinite(points) && points > 0) {
      return [{
        kind: "points",
        competition: entry.competition,
        season: entry.season,
        points_gained: entry.points_gained,
        previous_points: entry.previous_points,
        new_points: entry.new_points,
      }];
    }
    return [];
  });
}

function normalizeActivity(rows) {
  return rows
    .map((item) => {
      const events = cleanEvents(item);
      const gained = Number(item.points_gained) > 0;
      const previousLevel = Number(item.previous_level);
      const newLevel = Number(item.new_level);
      const leveledUp =
        item.previous_level !== null &&
        item.previous_level !== undefined &&
        item.new_level !== null &&
        item.new_level !== undefined &&
        Number.isFinite(previousLevel) &&
        Number.isFinite(newLevel) &&
        newLevel > previousLevel;
      return {
        ...item,
        events,
        gained,
        previousLevel,
        newLevel,
        leveledUp,
        eligible: gained || leveledUp || events.length > 0,
      };
    })
    .filter((item) => item.eligible);
}

const teamCompetitionIds = new Set([
  "teams",
  "ladies_teams",
  "racketball_teams",
]);

// New points messages for a team competition carry the match that caused the
// points (migration 055). Older points messages do not, so fall back to pairing
// them with the team result saved at the same time and report only the newest
// match from that import as the source of the points.
const teamPointsPairWindowMs = 30 * 60 * 1000;

function latestTeamMatch(matches) {
  return matches.reduce((latest, match) => {
    if (!latest) return match;
    return String(match?.played_on || "") >= String(latest?.played_on || "")
      ? match
      : latest;
  }, null);
}

function attachTeamMatchToPoints(rows) {
  const sources = [];
  rows.forEach((row) => {
    if (row.gained) return;
    row.events.forEach((event) => {
      if (event.kind !== "team") return;
      const match = latestTeamMatch(
        Array.isArray(event.matches) ? event.matches : [],
      );
      if (!match) return;
      sources.push({
        playerKey: row.player_key,
        competition: event.competition,
        season: event.season,
        recorded: new Date(row.created_at).getTime(),
        match,
        used: false,
      });
    });
  });

  return rows.map((row) => {
    if (!row.gained) return row;
    const recorded = new Date(row.created_at).getTime();
    return {
      ...row,
      events: row.events.map((event) => {
        if (event.kind !== "points" || !teamCompetitionIds.has(event.competition)) {
          return event;
        }
        const carriedMatch = latestTeamMatch(
          Array.isArray(event.matches) ? event.matches : [],
        );
        if (carriedMatch) {
          return {
            ...event,
            season: event.season || carriedMatch.season,
            sourceMatch: carriedMatch,
          };
        }
        let best = null;
        sources.forEach((source) => {
          if (source.used) return;
          if (source.competition !== event.competition) return;
          if (source.playerKey !== row.player_key) return;
          const gap = Math.abs(source.recorded - recorded);
          if (!Number.isFinite(gap) || gap > teamPointsPairWindowMs) return;
          if (!best || gap < best.gap) best = { source, gap };
        });
        if (!best) return event;
        best.source.used = true;
        return {
          ...event,
          season: best.source.season,
          sourceMatch: best.source.match,
        };
      }),
    };
  });
}

function renderPreviewRow(item) {
  const events = item.events;
  const pointsEvents = events.filter((event) => event.kind === "points");
  const titleEvents = events.filter((event) => event.kind === "title");
  const teamEvents = events.filter((event) => event.kind === "team");

  const previousRank = Number(item.previous_rank);
  const newRank = Number(item.new_rank);
  const rankClimbed =
    item.gained &&
    item.previous_rank !== null &&
    item.previous_rank !== undefined &&
    item.new_rank !== null &&
    item.new_rank !== undefined &&
    Number.isInteger(previousRank) &&
    Number.isInteger(newRank) &&
    newRank > 0 &&
    newRank < previousRank;

  const changeParts = [];
  if (titleEvents.length === 1) {
    changeParts.push("Title unlocked");
  } else if (titleEvents.length > 1) {
    changeParts.push(`${titleEvents.length} titles unlocked`);
  }

  const teamMatchesByCompetition = new Map();
  teamEvents.forEach((event) => {
    const matches = Array.isArray(event.matches) ? event.matches : [];
    if (matches.length) {
      teamMatchesByCompetition.set(event.competition, matches);
    }
  });
  const teamPointsByCompetition = new Map();
  pointsEvents.forEach((event) => {
    if (event.sourceMatch) {
      changeParts.push(teamMatchLabel(event.sourceMatch, event.competition));
      return;
    }
    if (teamMatchesByCompetition.has(event.competition)) {
      const current = teamPointsByCompetition.get(event.competition) || 0;
      teamPointsByCompetition.set(
        event.competition,
        current + Number(event.points_gained || 0),
      );
      return;
    }
    changeParts.push(
      `${competitionName(event.competition)}: +${formatPoints(event.points_gained)} ${competitionPointsLabel(event.competition)}`,
    );
  });
  if (!pointsEvents.length && !titleEvents.length && item.gained) {
    changeParts.push(`+${formatPoints(item.points_gained)} Community Points`);
  }

  const teamLabels = [];
  teamEvents.forEach((event) => {
    const matches = Array.isArray(event.matches) ? event.matches : [];
    matches.forEach((match) => {
      const label = teamMatchLabel(match, event.competition);
      const existing = teamLabels.find(
        (entry) => entry.label === label && entry.competition === event.competition,
      );
      if (existing) {
        existing.count += 1;
      } else {
        teamLabels.push({ label, competition: event.competition, count: 1 });
      }
    });
  });
  const appliedTeamPoints = new Set();
  teamLabels.forEach((entry) => {
    const points = appliedTeamPoints.has(entry.competition)
      ? 0
      : teamPointsByCompetition.get(entry.competition) || 0;
    if (points) appliedTeamPoints.add(entry.competition);
    const pointsLabel = points
      ? ` (+${formatPoints(points)} Community ${points === 1 ? "Point" : "Points"})`
      : "";
    const matchLabel = entry.count > 1 ? ` ×${entry.count}` : "";
    changeParts.push(`${entry.label}${matchLabel}${pointsLabel}`);
  });

  const teamMatchCount = teamEvents.reduce(
    (total, event) => total + (Array.isArray(event.matches) ? event.matches.length : 0),
    0,
  );
  if (teamMatchCount && !teamLabels.length) {
    changeParts.push(
      `${teamMatchCount} team match ${teamMatchCount === 1 ? "result" : "results"} added or updated`,
    );
  }
  if (item.leveledUp) {
    changeParts.push(
      `Level ${formatNumber(item.previousLevel)} → ${formatNumber(item.newLevel)}`,
    );
  }

  if (!changeParts.length) return "";

  const changeLines = changeParts.map(
    (part) => `<div class="stats-change-line">${escapeHtml(part)}</div>`,
  );
  if (rankClimbed) {
    changeLines.push(
      `<div class="stats-change-line">` +
        `<a class="stats-player-link" href="#page-leaderboard" data-page-id="leaderboard" data-highlight-player-key="${escapeHtml(item.player_key || "")}">Community rank</a>` +
        ` #${formatNumber(previousRank)} → #${formatNumber(newRank)}` +
        `</div>`,
    );
  }

  // A team match reports through the points change, so label that row for the
  // league the match was played in rather than as a generic points gain.
  const gainedFromTeamMatch = pointsEvents.some((event) => event.sourceMatch);

  const updateLabel = titleEvents.length
    ? "Title unlocked"
    : teamEvents.length
      ? "Team results updated"
      : item.leveledUp
        ? "Level up"
        : item.gained && gainedFromTeamMatch
          ? "Hampshire League Match"
          : item.gained
            ? "Community Points gained"
            : rankClimbed
              ? "Community rank climbed"
              : "Community Points gained";

  const recorded = new Date(item.created_at);
  const recordedLabel = Number.isNaN(recorded.getTime())
    ? "Date unavailable"
    : recorded.toLocaleString([], {
        dateStyle: "medium",
        timeStyle: "short",
      });

  const detailedEvents = [];
  teamEvents.forEach((event) => {
    const matches = Array.isArray(event.matches) ? event.matches : [];
    const label = teamEventTitle(event, matches);
    detailedEvents.push(`
      <div class="stats-activity-event">
        <strong>${escapeHtml(label)} · ${escapeHtml(event.season || "Season")}</strong>
        <ul>${matches.map((match) => `<li>${escapeHtml(formatTeamMatch(match))}</li>`).join("")}</ul>
      </div>
    `);
  });
  titleEvents.forEach((event) => {
    // The title's internal rank is deliberately not shown to members.
    const points = Number(event.points_gained);
    const hasPoints =
      event.points_gained !== null &&
      event.points_gained !== undefined &&
      Number.isFinite(points);
    detailedEvents.push(`
      <div class="stats-activity-event">
        <strong>Title unlocked: ${escapeHtml(event.title || "Title")}</strong>
        ${hasPoints ? `<span>${communityPointsValue(points)} Community ${points === 1 ? "Point" : "Points"}</span>` : ""}
      </div>
    `);
  });
  pointsEvents.forEach((event) => {
    if (event.sourceMatch) {
      const label = teamEventTitle(event, [event.sourceMatch]);
      const points = Number(event.points_gained);
      const matchDate = new Date(`${event.sourceMatch.played_on}T00:00:00`);
      const matchDateLabel = Number.isNaN(matchDate.getTime())
        ? String(event.sourceMatch.played_on || "Date unavailable")
        : matchDate.toLocaleDateString([], { dateStyle: "medium" });
      const opponent = opponentProfileLink(
        event.sourceMatch.opponent_name,
        item.player_key,
      );
      detailedEvents.push(`
        <div class="stats-activity-event">
          <strong>${escapeHtml(label)} · ${escapeHtml(event.season || "Season")}</strong>
          <span>${communityPointsValue(points)} Community ${points === 1 ? "Point" : "Points"}</span>
          <ul><li>${escapeHtml(matchDateLabel)}${opponent ? ` · Played ${opponent}` : ""}</li></ul>
        </div>
      `);
      return;
    }
    const pointsLabel = competitionPointsLabel(event.competition);
    const isCommunityPoints = pointsLabel === "Community Points";
    const details = [
      isCommunityPoints
        ? `${communityPointsValue(event.points_gained)} ${escapeHtml(pointsLabel)}`
        : escapeHtml(`+${formatPoints(event.points_gained)} ${pointsLabel}`),
    ];
    if (event.season) details.push(escapeHtml(`${event.season} season`));
    detailedEvents.push(`
      <div class="stats-activity-event">
        <strong>${escapeHtml(competitionName(event.competition))}</strong>
        <span>${details.join(" · ")}</span>
      </div>
    `);
  });
  if (item.leveledUp) {
    detailedEvents.push(`
      <div class="stats-activity-event">
        <strong>Level up</strong>
        <span>Level ${formatNumber(item.previousLevel)} → ${formatNumber(item.newLevel)}</span>
      </div>
    `);
  }

  return `
    <tr data-player-key="${escapeHtml(item.player_key || "")}" data-club-ids="${[...rowClubIds(item)].join(" ")}">
      <td>${escapeHtml(updateLabel)}</td>
      <td>${playerProfileLink(item.player_name || "Community player", item.player_key)}</td>
      <td>${changeLines.join("")}</td>
      <td>${detailedEvents.length ? detailedEvents.join("") : "—"}</td>
      <td>${escapeHtml(recordedLabel)}</td>
    </tr>
  `;
}

function renderPreviewRows(rows) {
  return rows.map(renderPreviewRow).join("");
}

function renderOverviewPage() {
  const rows = filteredDisplayRows();
  const summary = overviewState.summary;
  const emptyNotice = overviewState.displayRows.length
    ? ""
    : `
      <div id="stats-overview-empty" class="stats-empty">
        <h3>No player progress recorded yet</h3>
        <p>Points earned, team results, title unlocks and level-ups will appear here as activity is recorded.</p>
      </div>
    `;
  const tableMarkup = `
    <div class="table-wrap" id="stats-overview-table" ${rows.length ? "" : "hidden"}>
      <table class="member-table">
        <thead><tr>
          <th scope="col">Update</th>
          <th scope="col">Player</th>
          <th scope="col">Change</th>
          <th scope="col">Event</th>
          <th scope="col">Recorded</th>
        </tr></thead>
        <tbody id="stats-overview-rows">${renderPreviewRows(rows)}</tbody>
      </table>
    </div>
  `;

  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">THE COMMUNITY SCOREBOARD</p>
          <h1>Competition stats</h1>
          <p class="member-copy">
            Competition results and player progress from the historic squash
            community records.
          </p>
        </div>
      </div>
      ${
        summary
          ? `
            <div class="stats-summary-grid">
              <article class="member-panel stats-summary-card">
                <span>RESULTS</span><strong>${summary.results.toLocaleString()}</strong>
                <small>Available to signed-in members</small>
              </article>
              <article class="member-panel stats-summary-card">
                <span>COMPETITIONS</span><strong>${summary.competitions.toLocaleString()}</strong>
                <small>With imported results</small>
              </article>
              <article class="member-panel stats-summary-card">
                <span>PLAYERS</span><strong>${summary.players.toLocaleString()}</strong>
                <small>On the Community Points leaderboard</small>
              </article>
            </div>
          `
          : `<p class="member-note">The summary counts could not be loaded, but the recent member activity below is still available.</p>`
      }
      <div class="member-panel stats-table-panel">
        <div class="stats-section-heading">
          <h2>Recent Member Activity</h2>
          <div class="stats-overview-filters">
            <input id="stats-overview-search" type="search" placeholder="Search activity…" aria-label="Search activity" />
            <select id="stats-overview-club-filter" aria-label="Filter by club">
              <option value="all" ${overviewState.filters.club === "all" ? "selected" : ""}>All clubs</option>
              ${overviewState.viewerClubs.length > 1 ? `<option value="mine" ${overviewState.filters.club === "mine" ? "selected" : ""}>My clubs</option>` : ""}
              ${overviewState.clubs
                .map(
                  (club) =>
                    `<option value="${escapeHtml(club.club_id)}"${overviewState.filters.club === club.club_id ? " selected" : ""}>${escapeHtml(club.display_name)}</option>`,
                )
                .join("")}
            </select>
            <label class="stats-overview-friends-filter">
              <input id="stats-overview-friends-filter" type="checkbox" ${overviewState.friendKeys ? "" : "disabled"} />
              Friends only
            </label>
            <span id="stats-overview-count">${overviewState.totalCount ? overviewState.totalCount.toLocaleString() : rows.length.toLocaleString()} updates${overviewState.hasMore ? " so far" : ""}</span>
          </div>
        </div>
        <p class="member-copy stats-section-copy">
          Points earned, team results, title unlocks and level-ups. Newest first.
        </p>
        ${emptyNotice}
        ${tableMarkup}
        <p id="stats-overview-filter-empty" class="member-note" hidden>No loaded updates match your search and filters. Try loading more updates, or clear the filters.</p>
        ${
          overviewState.hasMore
            ? `<button id="stats-overview-load-more" class="button button-outline stats-activity-load-more" type="button">Load more updates</button>`
            : rows.length
              ? '<p class="member-note">You are viewing the complete update history.</p>'
              : ""
        }
        <p id="stats-overview-status" class="member-note" role="status" aria-live="polite"></p>
      </div>
      <p class="member-note">
        The member site displays imported results using each member’s name-sharing
        choice. The original Google spreadsheets are separately published and
        may remain accessible outside this site until their sharing settings
        are changed.
      </p>
    </section>
  `;
}

function renderOverviewError(message) {
  return `
    <section class="stats-results">
      <div class="stats-page-heading">
        <div>
          <p class="member-eyebrow">THE COMMUNITY SCOREBOARD</p>
          <h1>Competition stats</h1>
        </div>
      </div>
      <div class="member-panel">
        <p class="member-error">${escapeHtml(message)}</p>
      </div>
    </section>
  `;
}

async function fetchActivityBatch(supabase, startOffset, displayTarget) {
  const rows = [];
  let hasMore = false;
  let totalCount = 0;
  let pages = 0;
  while (pages < 100) {
    // With filters active, keep fetching until displayTarget rows match
    // them (counted across everything loaded so far), not just until
    // displayTarget raw rows have been read.
    const loadedDisplay = attachTeamMatchToPoints(
      normalizeActivity([...overviewState.rawRows, ...rows]),
    );
    const matched = isFilterActive()
      ? loadedDisplay.filter(rowMatchesFilters).length
      : loadedDisplay.length;
    if (matched >= displayTarget || (pages > 0 && !hasMore)) break;

    const requested = isFilterActive()
      ? activityFetchSize
      : Math.min(Math.max(displayTarget - matched, 1), activityFetchSize);
    const { data, error } = await supabase.rpc(
      "community_stats_overview_activity",
      {
        limit_count: requested,
        offset_count: startOffset + rows.length,
      },
    );
    if (error) throw error;
    const fetchedRows = data || [];
    if (!fetchedRows.length) {
      hasMore = false;
      break;
    }
    rows.push(...fetchedRows);
    pages += 1;

    const total = Number(fetchedRows[0].total_count);
    if (Number.isFinite(total)) totalCount = total;

    hasMore = Number.isFinite(total)
      ? startOffset + rows.length < total
      : fetchedRows.length === requested;
  }
  return {
    rawRows: rows,
    displayRows: attachTeamMatchToPoints(normalizeActivity(rows)),
    totalCount,
    hasMore,
  };
}

export async function renderStatsOverviewPage(supabase) {
  resetStatsOverview();
  overviewState.summary = null;

  // Default the club filter to the signed-in player's own clubs: a single
  // club selects it, several clubs use the combined "My clubs" view, and
  // no tags leaves everything showing.
  overviewState.viewerClubs = await loadViewerClubs(supabase).catch(() => []);
  if (overviewState.viewerClubs.length === 1) {
    overviewState.filters.club = overviewState.viewerClubs[0];
  } else if (overviewState.viewerClubs.length > 1) {
    overviewState.filters.club = "mine";
  }

  const [summaryResult, activityResult, playerKeysResult, clubsResult, friendKeysResult] = await Promise.all([
    loadSummary(supabase).catch((error) => ({ error })),
    fetchActivityBatch(supabase, 0, 50).catch((error) => ({ error })),
    loadPlayerKeysByName(supabase).catch(() => new Map()),
    loadClubs(supabase).catch(() => []),
    loadFriendKeys(supabase).catch(() => null),
  ]);

  if (playerKeysResult instanceof Map) {
    overviewState.playerKeysByName = playerKeysResult;
  }
  overviewState.clubs = Array.isArray(clubsResult) ? clubsResult : [];
  overviewState.friendKeys =
    friendKeysResult instanceof Set ? friendKeysResult : null;

  if (!summaryResult.error) {
    overviewState.summary = summaryResult;
  }

  if (activityResult.error) {
    console.error(
      "Stats overview progress load failed:",
      activityResult.error.message,
    );
    return renderOverviewError(
      "Recent member activity could not be loaded. Please try again.",
    );
  }

  overviewState.rawRows = activityResult.rawRows;
  overviewState.displayRows = activityResult.displayRows;
  overviewState.totalCount = activityResult.totalCount;
  overviewState.hasMore = activityResult.hasMore;

  return renderOverviewPage();
}

function renderFilteredRows() {
  const filtered = filteredDisplayRows();
  const tbody = document.querySelector("#stats-overview-rows");
  if (tbody) tbody.innerHTML = renderPreviewRows(filtered);

  const table = document.querySelector("#stats-overview-table");
  if (table) table.hidden = filtered.length === 0;

  const empty = document.querySelector("#stats-overview-empty");
  if (empty) empty.hidden = overviewState.displayRows.length > 0;

  const filterEmpty = document.querySelector("#stats-overview-filter-empty");
  if (filterEmpty) filterEmpty.hidden = filtered.length > 0;

  return filtered.length;
}

function updateOverviewLoadMoreUI() {
  const count = document.querySelector("#stats-overview-count");
  if (count) {
    const visibleCount =
      overviewState.totalCount || overviewState.displayRows.length;
    count.textContent = `${visibleCount.toLocaleString()} updates${overviewState.hasMore ? " so far" : ""}`;
  }

  const button = document.querySelector("#stats-overview-load-more");
  if (!button) return;
  if (overviewState.hasMore) {
    button.disabled = false;
    button.textContent = "Load more updates";
  } else {
    button.replaceWith(
      Object.assign(document.createElement("p"), {
        className: "member-note",
        textContent: "You are viewing the complete update history.",
      }),
    );
  }
}

async function applyOverviewFilters(supabase) {
  renderFilteredRows();
  if (
    filteredDisplayRows().length >= 50 ||
    !overviewState.hasMore ||
    overviewState.loading
  ) {
    return;
  }

  overviewState.loading = true;
  const status = document.querySelector("#stats-overview-status");
  if (status) {
    status.textContent = "Loading matching updates…";
    status.classList.remove("member-error");
  }

  try {
    const batch = await fetchActivityBatch(
      supabase,
      overviewState.rawRows.length,
      50,
    );
    overviewState.rawRows.push(...batch.rawRows);
    overviewState.displayRows = attachTeamMatchToPoints(
      normalizeActivity(overviewState.rawRows),
    );
    overviewState.hasMore = batch.hasMore;
    if (batch.totalCount) overviewState.totalCount = batch.totalCount;
    if (status) status.textContent = "";
  } catch (error) {
    console.error("Filtered overview load failed:", error.message);
    if (status) {
      status.textContent =
        "Matching updates could not be loaded. Check your connection and try again.";
      status.classList.add("member-error");
    }
  }

  overviewState.loading = false;
  updateOverviewLoadMoreUI();
  renderFilteredRows();
}

export function connectStatsOverviewControls(supabase) {
  const searchInput = document.querySelector("#stats-overview-search");
  let searchTimer = null;
  searchInput?.addEventListener("input", () => {
    overviewState.filters.search = searchInput.value;
    renderFilteredRows();
    clearTimeout(searchTimer);
    searchTimer = setTimeout(() => applyOverviewFilters(supabase), 250);
  });

  const clubFilter = document.querySelector("#stats-overview-club-filter");
  clubFilter?.addEventListener("change", () => {
    overviewState.filters.club = clubFilter.value;
    applyOverviewFilters(supabase);
  });

  const friendsFilter = document.querySelector("#stats-overview-friends-filter");
  friendsFilter?.addEventListener("change", () => {
    overviewState.filters.friendsOnly = friendsFilter.checked;
    applyOverviewFilters(supabase);
  });

  const button = document.querySelector("#stats-overview-load-more");
  if (!button) return;

  button.addEventListener("click", async () => {
    if (overviewState.loading) return;
    overviewState.loading = true;
    button.disabled = true;
    button.textContent = "Loading updates…";

    const status = document.querySelector("#stats-overview-status");
    if (status) status.textContent = "";

    let batch;
    try {
      batch = await fetchActivityBatch(
        supabase,
        overviewState.rawRows.length,
        filteredDisplayRows().length + 25,
      );
    } catch (error) {
      console.error(
        "Stats overview pagination failed:",
        error.message,
      );
      if (status) {
        status.textContent =
          "More updates could not be loaded. Check your connection and try again.";
        status.classList.add("member-error");
      }
      button.disabled = false;
      button.textContent = "Load more updates";
      overviewState.loading = false;
      return;
    }

    overviewState.rawRows.push(...batch.rawRows);
    overviewState.displayRows = attachTeamMatchToPoints(
      normalizeActivity(overviewState.rawRows),
    );
    overviewState.hasMore = batch.hasMore;
    if (batch.totalCount) overviewState.totalCount = batch.totalCount;

    renderFilteredRows();
    updateOverviewLoadMoreUI();

    overviewState.loading = false;
  });
}
