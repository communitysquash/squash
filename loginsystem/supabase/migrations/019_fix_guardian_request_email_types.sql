-- Cast auth email values to text to match the guardian request RPC return type.

create or replace function public.admin_list_guardian_link_requests()
returns table (
  request_id uuid,
  guardian_user_id uuid,
  guardian_name text,
  guardian_email text,
  requested_junior_email text,
  status text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_member_admin() then
    raise exception 'Administrator access required';
  end if;

  return query
  select
    request.request_id,
    request.guardian_user_id,
    coalesce(profile.display_name, account.email::text)::text,
    account.email::text,
    request.requested_junior_email,
    request.status,
    request.created_at
  from public.community_guardian_requests as request
  join auth.users as account
    on account.id = request.guardian_user_id
  left join public.member_profiles as profile
    on profile.user_id = request.guardian_user_id
  where request.status = 'pending'
  order by request.created_at;
end;
$$;

revoke all on function public.admin_list_guardian_link_requests()
  from public, anon, authenticated;
grant execute on function public.admin_list_guardian_link_requests()
  to authenticated;
