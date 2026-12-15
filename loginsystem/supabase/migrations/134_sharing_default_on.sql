-- Sharing competition stats is the default (migration 134).
--
-- Signup already defaults to sharing (opt-out checkbox in
-- loginsystem, DB default true since 004); this reaffirms the
-- column default and turns sharing on for Katie Ford's account
-- specifically. She registered as "K L Ford" with the hide-name
-- box ticked, so her merged player's results (e.g. her
-- Generation Cup row with Rupert Ford) showed as "Anonymous
-- player". Accounts that deliberately opted out are not
-- touched -- only this account, at the site owner's request
-- after he merged her profiles (126ff context: 125/126).

alter table public.member_profiles
  alter column share_competition_stats set default true;

update public.member_profiles
set share_competition_stats = true
where user_id = 'cc7572f9-fa7b-437e-bb6d-3ddcce5959a8'::uuid
  and coalesce(share_competition_stats, true) = false;
