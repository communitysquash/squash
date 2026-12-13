import { sections } from "./config.js";

let loadPromise = null;

export function coachSessionPagesFromRows(rows) {
  return [...(rows || [])]
    .filter((row) => row && row.page_id && row.tab_name)
    .sort((left, right) => {
      const order = Number(left.sort_order || 0) - Number(right.sort_order || 0);
      if (order) return order;
      return String(left.source_gid || "").localeCompare(String(right.source_gid || ""));
    })
    .map((row) => ({
      id: row.page_id,
      label: row.tab_name,
      coachSession: row,
    }));
}

function replaceCoachSessionPages(rows) {
  const section = sections.find((candidate) => candidate.id === "racketball");
  if (!section) return [];
  const dynamicPages = coachSessionPagesFromRows(rows);
  section.pages = [
    ...section.pages.filter((page) => !page.coachSession),
    ...dynamicPages,
  ];
  return dynamicPages;
}

export function loadCoachSessionPages(supabase, { force = false } = {}) {
  if (force) loadPromise = null;
  if (loadPromise) return loadPromise;
  loadPromise = (async () => {
    const { data, error } = await supabase
      .from("community_coach_sessions")
      .select("*")
      .order("sort_order", { ascending: true })
      .order("source_gid", { ascending: true });
    if (error) throw error;
    return replaceCoachSessionPages(data || []);
  })().catch((error) => {
    loadPromise = null;
    throw error;
  });
  return loadPromise;
}
