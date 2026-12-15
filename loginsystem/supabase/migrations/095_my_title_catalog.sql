-- Full title catalogue for the "Your titles" page (migration 095).
--
-- community_my_titles() only returns unlocked titles (used for the
-- selector dropdown on My Account). The Your Titles page also lists
-- titles not yet unlocked, so this returns every catalogue title with
-- the caller's award (if any): is_unlocked is true when an award row
-- exists, or for site admins (who hold access to all titles, matching
-- community_my_titles). awarded_at is the unlock date (null for locked
-- titles and for admin-held titles without an award row).

create or replace function public.community_my_title_catalog()
returns table (
  title_id text,
  title text,
  rank integer,
  community_points numeric,
  awarded_at timestamptz,
  is_unlocked boolean,
  is_selected boolean
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    catalog.title_id,
    catalog.title,
    catalog.rank,
    catalog.community_points,
    award.created_at,
    award.title_id is not null or profile.role = 'admin',
    profile.selected_title_id = catalog.title_id
  from public.member_profiles as profile
  cross join public.community_titles as catalog
  left join public.community_title_awards as award
    on award.user_id = profile.user_id
   and award.title_id = catalog.title_id
  where profile.user_id = (select auth.uid())
  order by catalog.rank, catalog.title;
$$;

revoke all on function public.community_my_title_catalog() from public, anon, authenticated;
grant execute on function public.community_my_title_catalog() to authenticated;
