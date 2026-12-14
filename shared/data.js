// Shared Supabase read helpers. Pages fetch whole views by paging through
// them in blocks of 1000 rows (PostgREST's per-request cap).

export async function loadRows(
  supabase,
  view,
  { select = "*", orderBy = [], eq = null } = {},
) {
  const rows = [];
  const pageSize = 1000;
  for (let offset = 0; ; offset += pageSize) {
    let query = supabase.from(view).select(select);
    if (eq) query = query.eq(eq.column, eq.value);
    for (const column of orderBy) {
      query = query.order(column, { ascending: true });
    }
    const { data, error } = await query.range(offset, offset + pageSize - 1);
    if (error) {
      console.error(`${view} load failed:`, error.message);
      throw new Error("Competition information could not be loaded.");
    }
    rows.push(...(data || []));
    if (!data || data.length < pageSize) break;
  }
  return rows;
}
