import { CONFIGURATION } from "../../../squash/scripts/configuration.js";

const communityPointsSpreadsheetId =
  "1CkhufvaGOceBBE_hIp4XrIP--Ts8k3ZAgA2SKRiElRU";
const communityPointsSpreadsheetGid = "0";
const communityTitlesSpreadsheetGid = "993718739";
const communityCompetitionsSpreadsheetGid = "563114489";
const sectionHeadings = [
  "Wednesday Handicap",
  "Junior Handicap",
  "SLTC",
  "Teams",
  "Racketball Handicap",
  "Box Leagues",
  "Generation cup",
];

export function parseCsv(text) {
  const rows = [];
  let row = [];
  let field = "";
  let quoted = false;
  const source = text.replace(/^\uFEFF/, "");

  for (let index = 0; index < source.length; index += 1) {
    const character = source[index];

    if (quoted) {
      if (character === '"' && source[index + 1] === '"') {
        field += '"';
        index += 1;
      } else if (character === '"') {
        quoted = false;
      } else {
        field += character;
      }
    } else if (character === '"') {
      quoted = true;
    } else if (character === ",") {
      row.push(field);
      field = "";
    } else if (character === "\n" || character === "\r") {
      if (character === "\r" && source[index + 1] === "\n") index += 1;
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else {
      field += character;
    }
  }

  row.push(field);
  if (row.some((cell) => cell.trim())) rows.push(row);
  return rows;
}

function columnIndex(column) {
  return column.toUpperCase().charCodeAt(0) - 65;
}

function normalizeLabel(value) {
  return String(value || "").trim().toLowerCase().replace(/\s+/g, " ");
}

function sectionBounds(rows, column, sectionName) {
  const start = rows.findIndex(
    (row) =>
      normalizeLabel(row[column]) === normalizeLabel(sectionName) ||
      (
        sectionName === "Wednesday Handicap" &&
        normalizeLabel(row[column]).includes(normalizeLabel(sectionName))
      ),
  );
  if (start < 0) {
    throw new Error(`The Community Points sheet is missing the "${sectionName}" section.`);
  }

  const end = rows.findIndex(
    (row, index) =>
      index > start &&
      sectionHeadings.some(
        (heading) => normalizeLabel(row[column]) === normalizeLabel(heading),
      ),
  );
  return { start, end: end < 0 ? rows.length : end };
}

function sectionValue(rows, column, section, label) {
  const { start, end } = sectionBounds(rows, column, section);
  const index = rows.findIndex(
    (row, rowIndex) =>
      rowIndex > start &&
      rowIndex < end &&
      (
        normalizeLabel(row[column]) === normalizeLabel(label) ||
        normalizeLabel(row[column]) === normalizeLabel(`${label} place`)
      ),
  );
  if (index < 0) {
    throw new Error(`The Community Points sheet is missing "${label}" under "${section}".`);
  }
  const value = Number(rows[index][column + 1]);
  if (!Number.isFinite(value) || value < 0) {
    throw new Error(`The Community Points value for "${label}" under "${section}" is invalid.`);
  }
  return value;
}

function placementValues(rows, column, section, labels) {
  const { start, end } = sectionBounds(rows, column, section);
  return Object.fromEntries(
    labels.map((label) => [
      label.replace(/\D/g, ""),
      sectionValueInBounds(rows, column, start, end, label, section),
    ]),
  );
}

function sectionValueInBounds(rows, column, start, end, label, section) {
  const index = rows.findIndex(
    (row, rowIndex) =>
      rowIndex > start &&
      rowIndex < end &&
      (
        normalizeLabel(row[column]) === normalizeLabel(label) ||
        normalizeLabel(row[column]) === normalizeLabel(`${label} place`)
      ),
  );
  if (index < 0) {
    throw new Error(`The Community Points sheet is missing "${label}" under "${section}".`);
  }
  const value = Number(rows[index][column + 1]);
  if (!Number.isFinite(value) || value < 0) {
    throw new Error(`The Community Points value for "${label}" under "${section}" is invalid.`);
  }
  return value;
}

function placementRanges(rows, column, section, labels) {
  const { start, end } = sectionBounds(rows, column, section);
  return labels.map((label) => {
    const points = sectionValueInBounds(rows, column, start, end, label, section);
    const [minimum, maximum] = label.split("-").map(Number);
    return { minimum, maximum, points };
  });
}

function numericRowsAfter(rows, column, section, label) {
  const { start, end } = sectionBounds(rows, column, section);
  const headingIndex = rows.findIndex(
    (row, index) =>
      index > start &&
      index < end &&
      normalizeLabel(row[column]) === normalizeLabel(label),
  );
  if (headingIndex < 0) {
    throw new Error(`The Community Points sheet is missing "${label}" under "${section}".`);
  }
  const entries = {};
  for (let index = headingIndex + 1; index < end; index += 1) {
    const key = String(rows[index][column] || "").trim().replace(/\D/g, "");
    const value = Number(rows[index][column + 1]);
    if (!key || !Number.isFinite(value) || value < 0) break;
    entries[key] = value;
  }
  if (!Object.keys(entries).length) {
    throw new Error(`The Community Points sheet has no values under "${label}".`);
  }
  return entries;
}

// Finds a rules section by its heading anywhere in the sheet, so sections
// can be added or moved without breaking the parser's column offsets.
function findSectionColumn(rows, sectionName) {
  const target = normalizeLabel(sectionName);
  for (const row of rows) {
    for (let column = 0; column < row.length; column += 1) {
      const cell = normalizeLabel(row[column]);
      if (
        cell === target ||
        (sectionName === "Wednesday Handicap" && cell.includes(target))
      ) {
        return column;
      }
    }
  }
  throw new Error(`The Community Points sheet is missing the "${sectionName}" section.`);
}

export async function fetchCommunityPointsRules() {
  const url = new URL(
    `https://docs.google.com/spreadsheets/d/${communityPointsSpreadsheetId}/gviz/tq`,
  );
  url.searchParams.set("tqx", "out:csv");
  url.searchParams.set("gid", communityPointsSpreadsheetGid);
  const response = await fetch(url);
  if (!response.ok) {
    throw new Error(`Could not read the Community Points rules sheet (HTTP ${response.status}).`);
  }
  const text = await response.text();
  if (/^\s*</.test(text)) {
    throw new Error("Google returned a web page instead of the Community Points rules CSV.");
  }
  const rows = parseCsv(text);
  const columns = {
    peteroberts: findSectionColumn(rows, "Wednesday Handicap"),
    juniorclubnight: findSectionColumn(rows, "Junior Handicap"),
    sltc: findSectionColumn(rows, "SLTC"),
    teams: findSectionColumn(rows, "Teams"),
    racketballclubnight: findSectionColumn(rows, "Racketball Handicap"),
    boxleagues: findSectionColumn(rows, "Box Leagues"),
    generationcup: findSectionColumn(rows, "Generation cup"),
  };
  const placementLabels = ["1st", "2nd", "3rd", "4th"];
  const seasonPlacements = (column, section, labels = placementLabels) =>
    placementValues(rows, column, section, labels);
  const rules = {
    rounding: "floor",
    competitions: {
      peteroberts: {
        weighted_fields: {
          wins: "win_match",
          weeklyWins: "weekly_wins",
          runnersUp: "weekly_runner_up",
          weeks: "weeks_played",
        },
        win_match: sectionValue(rows, columns.peteroberts, "Wednesday Handicap", "Win Match"),
        weekly_wins: sectionValue(rows, columns.peteroberts, "Wednesday Handicap", "Weekly Wins"),
        weekly_runner_up: sectionValue(rows, columns.peteroberts, "Wednesday Handicap", "Weekly RU"),
        weeks_played: sectionValue(rows, columns.peteroberts, "Wednesday Handicap", "Weeks Played"),
        season_placements: seasonPlacements(
          columns.peteroberts,
          "Wednesday Handicap",
          ["1st", "2nd", "3rd", "4th", "5th"],
        ),
        season_ranges: placementRanges(
          rows,
          columns.peteroberts,
          "Wednesday Handicap",
          ["6-10", "11-25", "26-50"],
        ),
      },
      juniorclubnight: {
        weighted_fields: {
          weeks: "each_week_played",
          score: "each_point",
        },
        each_week_played: sectionValue(rows, columns.juniorclubnight, "Junior Handicap", "Each Week played"),
        each_point: sectionValue(rows, columns.juniorclubnight, "Junior Handicap", "Each point"),
        season_placements: seasonPlacements(
          columns.juniorclubnight,
          "Junior Handicap",
          ["1st", "2nd", "3rd", "4th", "5th"],
        ),
      },
      sltc: {
        weighted_fields: { points: "each_point" },
        each_point: sectionValue(rows, columns.sltc, "SLTC", "Points"),
        season_placements: seasonPlacements(columns.sltc, "SLTC"),
      },
      teams: {
        matches_played: sectionValue(rows, columns.teams, "Teams", "matches play"),
        games_won: sectionValue(rows, columns.teams, "Teams", "Games won"),
        matches_won: sectionValue(rows, columns.teams, "Teams", "Matches won"),
        team_multipliers: numericRowsAfter(rows, columns.teams, "Teams", "Team multiplier"),
      },
      racketballclubnight: {
        weighted_fields: { score: "each_point" },
        each_point: sectionValue(rows, columns.racketballclubnight, "Racketball Handicap", "Each point"),
        season_placements: seasonPlacements(columns.racketballclubnight, "Racketball Handicap"),
      },
      boxleagues: {
        seasons_played: sectionValue(rows, columns.boxleagues, "Box Leagues", "Seasons played"),
        matches_played: sectionValue(rows, columns.boxleagues, "Box Leagues", "Matches played"),
        matches_won: sectionValue(rows, columns.boxleagues, "Box Leagues", "Matches won"),
        league_points: sectionValue(rows, columns.boxleagues, "Box Leagues", "League points"),
        league_championships: sectionValue(rows, columns.boxleagues, "Box Leagues", "League Championships"),
        highest_league_bonus: numericRowsAfter(rows, columns.boxleagues, "Box Leagues", "Highest league bonus"),
      },
      generationcup: {
        weighted_fields: { score: "each_point" },
        each_point: sectionValue(rows, columns.generationcup, "Generation cup", "Points"),
        season_placements: seasonPlacements(columns.generationcup, "Generation cup"),
      },
    },
  };
  return rules;
}

// Which bucket each competition's points belong to (Lee, Abshot or
// General), read from the Competitions tab. Teams are not listed there:
// team points follow the club of the team played for, in the database.
const competitionBucketNames = {
  peteroberts: ["wednesday handicap", "wednesday handicap 2022 and later"],
  peteroberts_before_2022: ["wednesday handicap <2022", "wednesday handicap pre-2022"],
  juniorclubnight: ["junior handicap"],
  sltc: ["squash levels team challenge", "sltc"],
  racketballclubnight: ["racketball night", "racketball handicap"],
  boxleagues: ["box leagues"],
  generationcup: ["generation cup"],
  teams: ["teams"],
  ladies_teams: ["ladies teams", "ladies team"],
  racketball_teams: ["racketball teams", "racketball team"],
};

const competitionBucketValues = {
  lee: "lee",
  abshot: "abshot",
  alverstoke: "alverstoke",
  general: "general",
  dynamic: "dynamic",
};

export async function fetchCompetitionBuckets() {
  const url = new URL(
    `https://docs.google.com/spreadsheets/d/${communityPointsSpreadsheetId}/gviz/tq`,
  );
  url.searchParams.set("tqx", "out:csv");
  url.searchParams.set("gid", communityCompetitionsSpreadsheetGid);
  const response = await fetch(url);
  if (!response.ok) {
    throw new Error(`Could not read the Competitions sheet (HTTP ${response.status}).`);
  }
  const text = await response.text();
  if (/^\s*</.test(text)) {
    throw new Error("Google returned a web page instead of the Competitions sheet CSV.");
  }
  const rows = parseCsv(text);
  const headerIndex = rows.findIndex((row) =>
    row.map(normalizeLabel).includes("bucket"),
  );
  if (headerIndex < 0) {
    throw new Error('The Competitions sheet must have a "Bucket" column.');
  }
  const bucketColumn = rows[headerIndex].map(normalizeLabel).indexOf("bucket");

  const buckets = {};
  rows.slice(headerIndex + 1).forEach((row) => {
    if (!row.some((cell) => cell.trim())) return;
    const nameCell = [...row.slice(0, bucketColumn)]
      .reverse()
      .find((cell) => cell.trim());
    const bucketCell = String(row[bucketColumn] || "").trim();
    const competitionName = String(nameCell || "").trim();
    if (!competitionName && !bucketCell) return;
    if (!competitionName || !bucketCell) {
      throw new Error(
        "The Competitions sheet has a row missing a competition name or bucket.",
      );
    }
    const competitionId = Object.entries(competitionBucketNames).find(
      ([, names]) => names.includes(normalizeLabel(competitionName)),
    )?.[0];
    if (!competitionId) {
      throw new Error(
        `The Competitions sheet lists "${competitionName}", which is not a known competition.`,
      );
    }
    const bucket = competitionBucketValues[normalizeLabel(bucketCell)];
    if (!bucket) {
      throw new Error(
        `The Competitions sheet has an invalid bucket "${bucketCell}" for "${competitionName}". Use Lee, Abshot, Alverstoke, General or Dynamic.`,
      );
    }
    const isTeamCompetition =
      competitionId === "teams" ||
      competitionId === "ladies_teams" ||
      competitionId === "racketball_teams";
    if (bucket === "dynamic" && !isTeamCompetition) {
      throw new Error(
        `Only Teams can use the Dynamic bucket ("${competitionName}" cannot).`,
      );
    }
    if (buckets[competitionId]) {
      throw new Error(
        `The Competitions sheet lists "${competitionName}" more than once.`,
      );
    }
    buckets[competitionId] = bucket;
  });

  const required = [
    "peteroberts",
    "juniorclubnight",
    "sltc",
    "racketballclubnight",
    "boxleagues",
    "generationcup",
  ];
  const missing = required.filter((id) => !buckets[id]);
  if (missing.length) {
    throw new Error(
      `The Competitions sheet is missing a bucket for: ${missing.join(", ")}.`,
    );
  }
  return buckets;
}

// Optional "Competition sources" tab in the rules spreadsheet: one row per
// competition season (Competition, Season, Spreadsheet, Gid), so a new
// season is a spreadsheet edit rather than a code change. When the tab is
// absent the built-in configuration is used unchanged.
const competitionSourcesSheetName = "Competition sources";

function splitSingleCellRows(rows) {
  return rows.map((row) => {
    const populated = row.filter((cell) => String(cell || "").trim());
    if (populated.length === 1 && populated[0].includes(",")) {
      return populated[0].split(",").map((cell) => cell.trim());
    }
    return row;
  });
}

export async function fetchCompetitionSources() {
  let text;
  try {
    const url = new URL(
      `https://docs.google.com/spreadsheets/d/${communityPointsSpreadsheetId}/gviz/tq`,
    );
    url.searchParams.set("tqx", "out:csv");
    url.searchParams.set("sheet", competitionSourcesSheetName);
    const response = await fetch(url);
    if (!response.ok) return null;
    text = await response.text();
  } catch {
    return null;
  }
  if (/^\s*</.test(text)) return null;

  const rows = parseCsv(text).filter((row) => row.some((cell) => cell.trim()));
  if (!rows.length) return null;

  // Tolerate the whole block pasted into a single cell: split any row that
  // arrived as one comma-filled cell back into columns.
  const splitRows = splitSingleCellRows(rows);

  const headerIndex = splitRows.findIndex((row) => {
    const headings = row.map(normalizeLabel);
    return (
      headings.some((cell) => cell.includes("competition")) &&
      headings.some((cell) => cell.includes("season")) &&
      headings.some((cell) => cell.includes("spreadsheet")) &&
      headings.some(
        (cell) =>
          cell === "gid" ||
          cell.includes("gid") ||
          cell === "tab" ||
          cell.includes("tab id") ||
          cell.includes("tab gid"),
      )
    );
  });
  if (headerIndex < 0) {
    // Google returns the first tab when the named tab does not exist yet;
    // recognise the rules sheet coming back and treat it as "no registry".
    const looksLikeRulesSheet = splitRows
      .flat()
      .some((cell) => normalizeLabel(cell).includes("rules for website points"));
    if (looksLikeRulesSheet) return null;
    throw new Error(
      `The "${competitionSourcesSheetName}" tab must have Competition, Season, Spreadsheet and Gid columns.`,
    );
  }
  const headings = splitRows[headerIndex].map(normalizeLabel);
  const competitionColumn = headings.findIndex((cell) =>
    cell.includes("competition"),
  );
  const seasonColumn = headings.findIndex((cell) => cell.includes("season"));
  const spreadsheetColumn = headings.findIndex((cell) =>
    cell.includes("spreadsheet"),
  );
  const gidColumn = headings.findIndex(
    (cell) =>
      cell === "gid" ||
      cell.includes("gid") ||
      cell === "tab" ||
      cell.includes("tab id") ||
      cell.includes("tab gid"),
  );

  const aliasToCompetitionId = new Map();
  Object.entries(competitionBucketNames).forEach(([competitionId, names]) => {
    if (competitionId === "peteroberts_before_2022") return;
    if (!CONFIGURATION.competitions.some((entry) => entry.id === competitionId)) {
      return;
    }
    names.forEach((name) => aliasToCompetitionId.set(name, competitionId));
    aliasToCompetitionId.set(normalizeLabel(competitionId), competitionId);
  });

  const sources = {};
  const seen = new Set();
  splitRows.slice(headerIndex + 1).forEach((row, offset) => {
    const rowNumber = headerIndex + offset + 2;
    const competitionName = String(row[competitionColumn] || "").trim();
    const season = String(row[seasonColumn] || "").trim();
    const spreadsheetId = String(row[spreadsheetColumn] || "").trim();
    const gid = String(row[gidColumn] || "").trim();
    if (!competitionName && !season && !spreadsheetId && !gid) return;
    if (!competitionName || !season || !spreadsheetId || !gid) {
      throw new Error(
        `The "${competitionSourcesSheetName}" tab row ${rowNumber} is missing a competition, season, spreadsheet or gid.`,
      );
    }
    const competitionId = aliasToCompetitionId.get(
      normalizeLabel(competitionName),
    );
    if (!competitionId) {
      throw new Error(
        `The "${competitionSourcesSheetName}" tab lists "${competitionName}" on row ${rowNumber}, which is not a known spreadsheet competition.`,
      );
    }
    if (!/^(\d{4}\/\d{2,4}|[A-Za-z0-9_-]+)$/.test(season)) {
      throw new Error(
        `The "${competitionSourcesSheetName}" tab row ${rowNumber} has an invalid season "${season}" (use e.g. 2026/27, or alltime).`,
      );
    }
    if (!/^[A-Za-z0-9_-]{10,}$/.test(spreadsheetId)) {
      throw new Error(
        `The "${competitionSourcesSheetName}" tab row ${rowNumber} has an invalid spreadsheet ID.`,
      );
    }
    if (!/^\d+$/.test(gid)) {
      throw new Error(
        `The "${competitionSourcesSheetName}" tab row ${rowNumber} has an invalid tab gid "${gid}".`,
      );
    }
    const seenKey = `${competitionId}|${season}`;
    if (seen.has(seenKey)) {
      throw new Error(
        `The "${competitionSourcesSheetName}" tab lists ${competitionName} ${season} more than once.`,
      );
    }
    seen.add(seenKey);

    sources[competitionId] ||= {
      spreadsheetId,
      seasons: [],
    };
    sources[competitionId].seasons.push({ season, gid, spreadsheetId });
  });

  return Object.keys(sources).length ? sources : null;
}

// Optional "Players" tab: canonical players, name aliases and LeagueMaster
// IDs (see docs/player-registry.md). Absent tab means no sync (the Admin
// merge tool still writes the same tables). Rows are upsert-only.
const playerRegistrySheetName = "Players";

export async function fetchPlayerRegistry() {
  let text;
  try {
    const url = new URL(
      `https://docs.google.com/spreadsheets/d/${communityPointsSpreadsheetId}/gviz/tq`,
    );
    url.searchParams.set("tqx", "out:csv");
    url.searchParams.set("sheet", playerRegistrySheetName);
    const response = await fetch(url);
    if (!response.ok) return null;
    text = await response.text();
  } catch {
    return null;
  }
  if (/^\s*</.test(text)) return null;

  const rows = splitSingleCellRows(
    parseCsv(text).filter((row) => row.some((cell) => cell.trim())),
  );
  if (!rows.length) return null;

  const headerIndex = rows.findIndex((row) => {
    const headings = row.map(normalizeLabel);
    return (
      headings.includes("name") &&
      headings.some((cell) => cell.includes("canonical") && cell.includes("key")) &&
      headings.some((cell) => cell.includes("canonical") && cell.includes("name"))
    );
  });
  if (headerIndex < 0) {
    const looksLikeRulesSheet = rows
      .flat()
      .some((cell) => normalizeLabel(cell).includes("rules for website points"));
    if (looksLikeRulesSheet) return null;
    throw new Error(
      `The "${playerRegistrySheetName}" tab must have Name, Canonical key and Canonical name columns.`,
    );
  }

  const headings = rows[headerIndex].map(normalizeLabel);
  const nameColumn = headings.indexOf("name");
  const keyColumn = headings.findIndex(
    (cell) => cell.includes("canonical") && cell.includes("key"),
  );
  const canonicalNameColumn = headings.findIndex(
    (cell) => cell.includes("canonical") && cell.includes("name"),
  );
  const leagueClubColumn = headings.findIndex(
    (cell) =>
      (cell.includes("league") && cell.includes("club")) || cell === "club",
  );
  const leagueIdColumn = headings.findIndex(
    (cell) =>
      (cell.includes("league") && cell.includes("id")) ||
      cell === "source id" ||
      cell === "player id",
  );
  if ((leagueClubColumn < 0) !== (leagueIdColumn < 0)) {
    throw new Error(
      `The "${playerRegistrySheetName}" tab needs both LeagueMaster club and LeagueMaster ID columns, or neither.`,
    );
  }

  const players = new Map();
  const aliases = new Map();
  const sourceIds = new Map();

  rows.slice(headerIndex + 1).forEach((row, offset) => {
    const rowNumber = headerIndex + offset + 2;
    const name = String(row[nameColumn] || "").trim();
    const canonicalKeyRaw = String(row[keyColumn] || "").trim();
    const canonicalName = String(row[canonicalNameColumn] || "").trim();
    const leagueClub =
      leagueClubColumn >= 0
        ? String(row[leagueClubColumn] || "").trim().toLowerCase()
        : "";
    const leagueId =
      leagueIdColumn >= 0 ? String(row[leagueIdColumn] || "").trim() : "";

    if (!name && !canonicalKeyRaw && !canonicalName && !leagueClub && !leagueId) {
      return;
    }
    if (!name || !canonicalKeyRaw || !canonicalName) {
      throw new Error(
        `The "${playerRegistrySheetName}" tab row ${rowNumber} is missing a name, canonical key or canonical name.`,
      );
    }
    const canonicalKey = canonicalKeyRaw.toLowerCase();
    const aliasKey = name.toLowerCase();
    // Player keys are lowercased names, so they can contain characters
    // such as brackets and apostrophes ("chris (steve's friend)").
    if (!canonicalKey || /[\r\n]/.test(canonicalKey)) {
      throw new Error(
        `The "${playerRegistrySheetName}" tab row ${rowNumber} has an invalid canonical key "${canonicalKeyRaw}".`,
      );
    }

    const isSelfRow =
      aliasKey === canonicalKey ||
      normalizeLabel(name) === normalizeLabel(canonicalName);
    if (isSelfRow) {
      const existing = players.get(canonicalKey);
      if (existing && normalizeLabel(existing) !== normalizeLabel(canonicalName)) {
        throw new Error(
          `The "${playerRegistrySheetName}" tab gives ${canonicalKey} two different canonical names.`,
        );
      }
      players.set(canonicalKey, canonicalName);
    } else {
      const existing = aliases.get(aliasKey);
      if (existing && existing.canonical_player_key !== canonicalKey) {
        throw new Error(
          `The "${playerRegistrySheetName}" tab routes "${name}" to two different players.`,
        );
      }
      aliases.set(aliasKey, {
        alias_player_key: aliasKey,
        canonical_player_key: canonicalKey,
        canonical_player_name: canonicalName,
      });
    }

    if (leagueClub || leagueId) {
      if (!leagueClub || !leagueId) {
        throw new Error(
          `The "${playerRegistrySheetName}" tab row ${rowNumber} needs both a LeagueMaster club and ID, or neither.`,
        );
      }
      if (!/^\d+$/.test(leagueId)) {
        throw new Error(
          `The "${playerRegistrySheetName}" tab row ${rowNumber} has an invalid LeagueMaster ID "${leagueId}".`,
        );
      }
      const sourceKey = `${leagueClub}|${leagueId}`;
      const existing = sourceIds.get(sourceKey);
      if (existing && existing.player_key !== canonicalKey) {
        throw new Error(
          `The "${playerRegistrySheetName}" tab binds LeagueMaster ${leagueClub} ID ${leagueId} to two different players.`,
        );
      }
      sourceIds.set(sourceKey, {
        club_id: leagueClub,
        source_player_id: leagueId,
        player_key: canonicalKey,
      });
    }
  });

  for (const alias of aliases.values()) {
    if (!players.has(alias.canonical_player_key)) {
      throw new Error(
        `The "${playerRegistrySheetName}" tab routes "${alias.alias_player_key}" to canonical key "${alias.canonical_player_key}", which has no player row of its own. Add one.`,
      );
    }
  }
  for (const sourceId of sourceIds.values()) {
    if (!players.has(sourceId.player_key)) {
      throw new Error(
        `The "${playerRegistrySheetName}" tab binds a LeagueMaster ID to canonical key "${sourceId.player_key}", which has no player row of its own. Add one.`,
      );
    }
  }

  if (!players.size && !aliases.size && !sourceIds.size) return null;
  return {
    players: [...players.entries()].map(([player_key, display_name]) => ({
      player_key,
      display_name,
    })),
    aliases: [...aliases.values()],
    source_ids: [...sourceIds.values()],
  };
}

export async function fetchCommunityTitles() {
  const url = new URL(
    `https://docs.google.com/spreadsheets/d/${communityPointsSpreadsheetId}/gviz/tq`,
  );
  url.searchParams.set("tqx", "out:csv");
  url.searchParams.set("gid", communityTitlesSpreadsheetGid);

  const response = await fetch(url);
  if (!response.ok) {
    throw new Error(`Could not read the title catalogue sheet (HTTP ${response.status}).`);
  }
  const text = await response.text();
  if (/^\s*</.test(text)) {
    throw new Error("Google returned a web page instead of the title catalogue CSV.");
  }
  const rows = parseCsv(text);
  const headerIndex = rows.findIndex((row) => {
    const headings = row.map(normalizeLabel);
    return headings.includes("rank") &&
      headings.includes("title") &&
      headings.includes("cp");
  });
  if (headerIndex < 0) {
    throw new Error('The title catalogue sheet must have "rank", "title", and "CP" columns.');
  }

  const headings = rows[headerIndex].map(normalizeLabel);
  const rankColumn = headings.indexOf("rank");
  const titleColumn = headings.indexOf("title");
  const pointsColumn = headings.indexOf("cp");
  const seenIds = new Set();
  const seenTitles = new Set();
  const titles = [];

  for (const [offset, row] of rows.slice(headerIndex + 1).entries()) {
    if (!row.some((cell) => cell.trim())) continue;

    const title = String(row[titleColumn] || "").trim();
    const rankValue = String(row[rankColumn] || "").trim();
    const pointsValue = String(row[pointsColumn] || "").trim();
    const rank = Number(row[rankColumn]);
    const communityPoints = Number(row[pointsColumn]);
    const titleId = title.toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-|-$/g, "");
    const rowNumber = headerIndex + offset + 2;
    if (!title || !titleId || !rankValue || !pointsValue ||
      !Number.isInteger(rank) || rank < 0 ||
      !Number.isFinite(communityPoints) || communityPoints < 0) {
      throw new Error(`The title catalogue contains an invalid rank, title, or CP value on row ${rowNumber}.`);
    }

    const normalizedTitle = title.toLowerCase();
    if (seenIds.has(titleId) || seenTitles.has(normalizedTitle)) {
      throw new Error(`The title catalogue contains a duplicate title on row ${rowNumber}.`);
    }
    seenIds.add(titleId);
    seenTitles.add(normalizedTitle);
    titles.push({
      title_id: titleId,
      rank,
      title,
      community_points: communityPoints,
    });
  }

  if (!titles.length) {
    throw new Error("The title catalogue sheet does not contain any title rows.");
  }
  return titles;
}

export async function syncCommunityRulesFromSpreadsheet(supabase, onProgress = () => {}) {
  onProgress("Reading points rules, competition buckets and title catalogue…");
  const [rulesPayload, titleRows, competitionBuckets, competitionSources, playerRegistry] =
    await Promise.all([
      fetchCommunityPointsRules(),
      fetchCommunityTitles(),
      fetchCompetitionBuckets(),
      fetchCompetitionSources(),
      fetchPlayerRegistry(),
    ]);
  let sourceSeasonCount = 0;
  if (competitionSources) {
    rulesPayload.sources = competitionSources;
    sourceSeasonCount = Object.values(competitionSources).reduce(
      (count, entry) => count + entry.seasons.length,
      0,
    );
  }
  Object.entries(competitionBuckets).forEach(([competitionId, bucket]) => {
    if (competitionId === "peteroberts_before_2022") {
      rulesPayload.competitions.peteroberts.bucket_before_2022 = bucket;
    } else if (rulesPayload.competitions[competitionId]) {
      rulesPayload.competitions[competitionId].bucket = bucket;
    }
  });

  let playerRegistryResult = null;
  if (playerRegistry) {
    onProgress("Saving player registry…");
    const { data: registryData, error: registryError } = await supabase.rpc(
      "admin_sync_player_registry",
      { registry_payload: playerRegistry },
    );
    if (registryError) {
      console.error("Player registry sync failed:", registryError.message);
      throw new Error(
        `The Players tab was read, but Supabase could not save it: ${registryError.message}`,
      );
    }
    playerRegistryResult = registryData;
  }

  onProgress("Saving rules and recalculating Community Points…");

  const { data: result, error } = await supabase.rpc("admin_sync_community_rules", {
    rules_payload: rulesPayload,
    title_rows: titleRows,
  });
  if (error) {
    console.error("Community rules spreadsheet sync failed:", error.message);
    const errorCode = error.code ? ` (${error.code})` : "";
    throw new Error(
      `The rules spreadsheet was read, but Supabase could not save it${errorCode}: ${error.message}`,
    );
  }

  return {
    titleCount: Number(result?.title_count) || titleRows.length,
    playerCount: Number(result?.player_count) || 0,
    sourceSeasonCount,
    playerRegistryResult,
  };
}

async function fetchSeasonRows(competition, season) {
  const url = new URL(
    `https://docs.google.com/spreadsheets/d/${season.spreadsheetId || competition.spreadsheetId}/gviz/tq`,
  );
  url.searchParams.set("tqx", "out:csv");
  url.searchParams.set("gid", season.gid);

  const response = await fetch(url);
  if (!response.ok) {
    throw new Error(
      `Could not read the ${competition.id} ${season.season} spreadsheet tab (HTTP ${response.status}).`,
    );
  }

  const text = await response.text();
  if (/^\s*</.test(text)) {
    throw new Error(
      `Google returned a web page instead of CSV for ${competition.id} ${season.season}.`,
    );
  }
  return parseCsv(text);
}

function competitionsWithSources(sources) {
  if (!sources) return CONFIGURATION.competitions;
  return CONFIGURATION.competitions.map((competition) => {
    const registered = sources[competition.id];
    if (!registered?.seasons?.length) return competition;
    return {
      ...competition,
      spreadsheetId: registered.spreadsheetId || competition.spreadsheetId,
      seasons: registered.seasons,
    };
  });
}

export async function buildCompetitionImport(sources = null) {
  const statRows = [];
  let sheetCount = 0;

  for (const competition of competitionsWithSources(sources)) {
    // SLTC points now come from the scorecard system (migration
    // 131): the import must not read its sheet or rewrite its
    // rows. The database import also preserves 'sltc' rows.
    if (competition.id === "sltc") continue;
    for (const season of competition.seasons) {
      const rows = await fetchSeasonRows(competition, season);
      sheetCount += 1;

      for (const row of rows.slice(competition.startRow - 1)) {
        const record = Object.fromEntries(
          Object.entries(competition.columns).map(([field, column]) => [
            field,
            String(row[columnIndex(column)] ?? "").trim(),
          ]),
        );
        const playerName = record.name?.trim();
        if (!playerName) continue;

        const playerKey = playerName.toLowerCase();
        const details = { ...record };
        delete details.name;

        statRows.push({
          player_key: playerKey,
          player_name: playerName,
          competition: competition.id,
          season: season.season,
          details,
        });
      }
    }
  }

  return { statRows, sheetCount };
}

export async function importCompetitionData(supabase, onProgress = () => {}) {
  onProgress("Loading the saved Community Points rules…");
  const { data: communityPointsRules, error: rulesError } = await supabase.rpc(
    "community_points_get_rules",
  );
  if (rulesError) {
    console.error("Saved Community Points rules load failed:", rulesError.message);
    throw new Error(
      "Saved Community Points rules could not be loaded. Use Update rules spreadsheet first, then retry the stats refresh.",
    );
  }
  if (!communityPointsRules) {
    throw new Error(
      "No Community Points rules are saved yet. Use Update rules spreadsheet first, then retry the stats refresh.",
    );
  }

  onProgress("Reading the historic competition spreadsheets…");
  const { statRows, sheetCount } = await buildCompetitionImport(
    communityPointsRules.sources || null,
  );
  if (!statRows.length) {
    throw new Error("No competition records were found. Existing stats were not changed.");
  }

  onProgress(
    `Saving ${statRows.length.toLocaleString()} results across ${sheetCount} spreadsheet tabs…`,
  );
  const { data: result, error } = await supabase.rpc("admin_import_community_points", {
    stat_rows: statRows,
    rules_payload: communityPointsRules,
  });

  if (error) {
    console.error("Competition data import failed:", error.message);
    const errorCode = error.code ? ` (${error.code})` : "";
    throw new Error(
      `The spreadsheet data was read, but Supabase could not save it${errorCode}: ${error.message}`,
    );
  }

  return {
    resultCount: Number(result?.result_count) || statRows.length,
    playerCount: Number(result?.player_count) || 0,
    sheetCount,
  };
}
