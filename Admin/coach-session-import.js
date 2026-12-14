import { parseCsv } from "../Membersonly/pages/stats/import.js";

export const markSpreadsheetId = "1OlYedm1WPIIDEhKJ7dR-MK4daKUFaUfKCxjVlWN0FOs";

// Coach spreadsheets whose tabs become session pages. To add a coach, add
// one entry here: their workbook needs one tab per session in the standard
// layout, shared with anyone with the link. Tool grants scope by
// spreadsheetId (see Admin tool grants).
export const coachSessionSources = [
  {
    spreadsheetId: markSpreadsheetId,
    label: "Mark's sessions",
    ownerName: "Mark",
  },
];

function sourceOwnerLabel(source) {
  return source?.ownerName ? `${source.ownerName}'s` : source?.label || "Coach";
}

const labelFields = {
  "tab name": "tab_name",
  "title 1 overview": "title1_overview",
  "title 2 describer": "title2_describer",
  description: "description",
  when: "when_value",
  cost: "cost_value",
  coach: "coach_value",
  "footnote lime": "footnote_lime",
  "footnote title": "footnote_title",
  "footnote describer": "footnote_describer",
};

const detailFields = {
  when: ["when details", "when detail", "when note", "when notes"],
  cost: ["cost details", "cost detail", "cost note", "cost notes"],
  coach: ["coach details", "coach detail", "coach note", "coach notes"],
};

const requiredFields = [
  "tab_name",
  "title1_overview",
  "title2_describer",
  "description",
  "when_value",
  "cost_value",
  "coach_value",
  "footnote_lime",
  "footnote_title",
  "footnote_describer",
];

const requiredLabels = {
  tab_name: "Tab name",
  title1_overview: "Title 1 Overview",
  title2_describer: "Title 2 Describer",
  description: "Description",
  when_value: "When",
  cost_value: "Cost",
  coach_value: "Coach",
  footnote_lime: "Footnote Lime",
  footnote_title: "Footnote title",
  footnote_describer: "Footnote describer",
};

function normalizeLabel(value) {
  return String(value || "").trim().toLowerCase().replace(/\s+/g, " ");
}

export function slugifySessionName(value) {
  const slug = String(value || "")
    .toLowerCase()
    .replace(/&/g, " and ")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
  return slug || "session";
}

function fieldsByLabel(rows) {
  const fields = {};
  const knownLabels = new Set([
    ...Object.keys(labelFields),
    ...Object.values(detailFields).flat(),
  ]);
  for (const row of rows || []) {
    const labelIndex = (row || []).findIndex((cell) =>
      knownLabels.has(normalizeLabel(cell)),
    );
    if (labelIndex < 0) continue;
    const label = normalizeLabel(row[labelIndex]);
    if (fields[label] !== undefined) continue;
    // Editors keep label and value in neighbouring columns (B/C in the
    // original tabs, C/D in a copied tab with a shifted layout), so the
    // value is always the cell right after the label.
    fields[label] = String(row[labelIndex + 1] ?? "").trim();
  }
  return fields;
}

function splitMainAndNote(rawValue, detailValue) {
  const value = String(rawValue || "").trim();
  const detail = String(detailValue || "").trim();
  if (detail) return { main: value, note: detail };
  const lines = value
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean);
  if (lines.length > 1) {
    return { main: lines[0], note: lines.slice(1).join(" ") };
  }
  return { main: value, note: "" };
}

export function parseCoachSessionTab(rows, tab, sortOrder, usedPageIds) {
  const fields = fieldsByLabel(rows);
  const presentFields = new Set(
    Object.entries(labelFields)
      .filter(([label]) => fields[label] !== undefined)
      .map(([, field]) => field),
  );
  const missingLabels = requiredFields
    .filter((field) => !presentFields.has(field))
    .map((field) => requiredLabels[field]);
  const tabName = String(fields["tab name"] || "").trim();
  const title = String(fields["title 2 describer"] || "").trim();
  if (!tabName && !missingLabels.includes(requiredLabels.tab_name)) {
    missingLabels.push(requiredLabels.tab_name);
  }
  if (!title && !missingLabels.includes(requiredLabels.title2_describer)) {
    missingLabels.push(requiredLabels.title2_describer);
  }
  if (missingLabels.length) {
    return { missingLabels };
  }

  const when = splitMainAndNote(
    fields.when,
    (detailFields.when.map((label) => fields[label]).find((value) => value) || ""),
  );
  const cost = splitMainAndNote(
    fields.cost,
    (detailFields.cost.map((label) => fields[label]).find((value) => value) || ""),
  );
  const coach = splitMainAndNote(
    fields.coach,
    (detailFields.coach.map((label) => fields[label]).find((value) => value) || ""),
  );

  let pageId = `coach-session-${slugifySessionName(tabName)}`;
  if (usedPageIds.has(pageId)) {
    pageId = `${pageId}-${String(tab.gid).replace(/[^a-z0-9]/gi, "") || sortOrder}`;
  }
  usedPageIds.add(pageId);

  return {
    session: {
      source_gid: String(tab.gid),
      source_tab_name: String(tab.name || ""),
      page_id: pageId,
      tab_name: tabName,
      title1_overview: fields["title 1 overview"] || "",
      title2_describer: title,
      description: fields.description || "",
      when_value: when.main,
      when_note: when.note,
      cost_value: cost.main,
      cost_note: cost.note,
      coach_value: coach.main,
      coach_note: coach.note,
      footnote_lime: fields["footnote lime"] || "",
      footnote_title: fields["footnote title"] || "",
      footnote_describer: fields["footnote describer"] || "",
      sort_order: sortOrder,
    },
  };
}

async function fetchText(url, failureMessage) {
  const response = await fetch(url);
  if (!response.ok) {
    throw new Error(`${failureMessage} (HTTP ${response.status}).`);
  }
  return response.text();
}

async function fetchSpreadsheetTabs(source) {
  const html = await fetchText(
    `https://docs.google.com/spreadsheets/d/${source.spreadsheetId}/htmlview`,
    `Could not read ${sourceOwnerLabel(source)} spreadsheet tab list`,
  );
  const tabs = [];
  const pattern = /items\.push\(\{name:\s*"([^"]+)".*?gid:\s*"(-?\d+)"/g;
  for (const match of html.matchAll(pattern)) {
    tabs.push({
      name: match[1].replace(/\\\//g, "/").replace(/\\"/g, '"'),
      gid: match[2],
    });
  }
  if (!tabs.length) {
    throw new Error(`No tabs could be found in ${sourceOwnerLabel(source)} spreadsheet.`);
  }
  return tabs;
}

async function fetchTabRows(source, gid) {
  const url = new URL(
    `https://docs.google.com/spreadsheets/d/${source.spreadsheetId}/export`,
  );
  url.searchParams.set("format", "csv");
  url.searchParams.set("gid", gid);
  const text = await fetchText(url, `Could not read a tab from ${sourceOwnerLabel(source)} spreadsheet`);
  if (/^\s*</.test(text)) {
    throw new Error(
      `Google returned a web page instead of a ${sourceOwnerLabel(source)} spreadsheet tab. Check the spreadsheet is shared with anyone with the link.`,
    );
  }
  return parseCsv(text);
}

export async function syncCoachSessions(supabase, source, onProgress = () => {}) {
  onProgress(`Finding the tabs in ${sourceOwnerLabel(source)} spreadsheet…`);
  const tabs = await fetchSpreadsheetTabs(source);

  const sessions = [];
  const skipped = [];
  const usedPageIds = new Set();
  for (const [index, tab] of tabs.entries()) {
    onProgress(
      `Reading tab ${index + 1} of ${tabs.length}: ${tab.name}…`,
    );
    const rows = await fetchTabRows(source, tab.gid);
    const parsed = parseCoachSessionTab(rows, tab, index, usedPageIds);
    if (parsed.session) {
      sessions.push(parsed.session);
    } else {
      skipped.push({
        tabName: tab.name,
        missingLabels: parsed.missingLabels,
      });
    }
  }

  if (!sessions.length) {
    const details = skipped
      .map((entry) => `${entry.tabName} (missing: ${entry.missingLabels.join(", ")})`)
      .join("; ");
    throw new Error(
      `No complete session tabs were found in ${sourceOwnerLabel(source)} spreadsheet. ${details}`,
    );
  }

  onProgress(
    `Saving ${sessions.length.toLocaleString()} session${sessions.length === 1 ? "" : "s"} to the database…`,
  );
  const { data, error } = await supabase.rpc("admin_sync_coach_sessions", {
    sessions_payload: sessions,
    spreadsheet_id: source.spreadsheetId,
  });
  if (error) throw error;

  return {
    count: Number(data) || sessions.length,
    skipped,
    totalTabs: tabs.length,
  };
}

export async function syncMarkCoachSessions(supabase, onProgress = () => {}) {
  return syncCoachSessions(supabase, coachSessionSources[0], onProgress);
}
