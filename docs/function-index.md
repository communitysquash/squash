# Database function/view index

Latest definition of each function/view. Migrations 001–064 now live in the
dated baseline (`000_baseline_2026-12-14_part1–4.sql`, fresh databases only;
originals archived in `migrations/archive-001-064/`). Names below point at the
original migration inside the baseline unless a newer numbered migration
redefines them. Regenerate after adding migrations from 065 onwards.

| Name | Latest definition |
| --- | --- |
| `admin_award_community_title` | `041_community_titles.sql` |
| `admin_delete_profile_shout` | `012_shout_notifications_and_moderation.sql` |
| `admin_grant_member_tool` | `053_scoped_tool_access.sql` |
| `admin_import_community_points` | `061_wednesday_handicap_eras.sql` |
| `admin_link_member` | `042_member_title_unlocks.sql` |
| `admin_list_community_members` | `008_community_moderation.sql` |
| `admin_list_community_titles` | `041_community_titles.sql` |
| `admin_list_guardian_link_requests` | `019_fix_guardian_request_email_types.sql` |
| `admin_list_member_tool_grants` | `053_scoped_tool_access.sql` |
| `admin_list_members` | `001_member_access.sql` |
| `admin_list_player_keys` | `041_community_titles.sql` |
| `admin_list_player_merge_candidates` | `038_player_merge_management.sql` |
| `admin_mark_player_names_not_same` | `039_fix_player_merge_exclusion.sql` |
| `admin_merge_player_profiles` | `037_admin_player_profile_merges.sql` |
| `admin_recalculate_community_points` | `035_community_points_rules.sql` |
| `admin_replace_competition_data` | `025_all_leaderboard_rank_changes.sql` |
| `admin_replace_team_stats` | `054_club_team_buckets.sql` |
| `admin_replace_team_stats_for_competition` | `054_club_team_buckets.sql` |
| `admin_resolve_guardian_link_request` | `009_account_guardians_avatars.sql` |
| `admin_revoke_member_tool` | `053_scoped_tool_access.sql` |
| `admin_set_community_moderator` | `008_community_moderation.sql` |
| `admin_sync_coach_sessions` | `053_scoped_tool_access.sql` |
| `admin_sync_community_rules` | `044_automatic_community_titles.sql` |
| `admin_unmark_player_names_not_same` | `038_player_merge_management.sql` |
| `community_add_friend` | `018_admin_unlimited_friends.sql` |
| `community_add_post` | `008_community_moderation.sql` |
| `community_add_profile_shout` | `012_shout_notifications_and_moderation.sql` |
| `community_admin_delete_guestbook_entry` | `023_public_guestbook.sql` |
| `community_avatar_is_unsubmitted` | `009_account_guardians_avatars.sql` |
| `community_avatar_upload_allowed` | `013_admin_progression_powers.sql` |
| `community_award_automatic_titles` | `046_spreadsheet_tie_break_rankings.sql` |
| `community_can_manage_avatar_path` | `009_account_guardians_avatars.sql` |
| `community_can_read_avatar_path` | `011_player_profiles_social.sql` |
| `community_can_use` | `013_admin_progression_powers.sql` |
| `community_canonicalize_player_result` | `038_player_merge_management.sql` |
| `community_create_topic` | `008_community_moderation.sql` |
| `community_edit_post` | `008_community_moderation.sql` |
| `community_fill_alias_player_name` | `038_player_merge_management.sql` |
| `community_forum_access` | `013_admin_progression_powers.sql` |
| `community_get_topic` | `006_community_forum.sql` |
| `community_guestbook_list` | `023_public_guestbook.sql` |
| `community_guestbook_sign` | `023_public_guestbook.sql` |
| `community_has_linked_player` | `013_admin_progression_powers.sql` |
| `community_is_moderator` | `009_account_guardians_avatars.sql` |
| `community_leaderboard_recent_points` | `022_leaderboard_recent_points.sql` |
| `community_list_friends` | `015_member_friends_list.sql` |
| `community_list_guardian_children` | `009_account_guardians_avatars.sql` |
| `community_list_guardian_requests` | `009_account_guardians_avatars.sql` |
| `community_list_incoming_friends` | `028_member_incoming_friends.sql` |
| `community_list_pending_avatars` | `009_account_guardians_avatars.sql` |
| `community_list_topics` | `006_community_forum.sql` |
| `community_member_name` | `006_community_forum.sql` |
| `community_my_points_activity` | `016_social_profiles_and_progress_history.sql` |
| `community_my_titles` | `042_member_title_unlocks.sql` |
| `community_player_activity` | `044_automatic_community_titles.sql` |
| `community_player_friends` | `040_player_profile_friends_list.sql` |
| `community_player_profile` | `033_team_results_activity_feed.sql` |
| `community_player_profile_role` | `016_social_profiles_and_progress_history.sql` |
| `community_player_progress_activity` | `056_player_feed_team_points.sql` |
| `community_player_selected_title` | `058_player_title_defaults.sql` |
| `community_points_for_result` | `064_generic_points_formula.sql` |
| `community_points_get_rules` | `035_community_points_rules.sql` |
| `community_points_json_number` | `035_community_points_rules.sql` |
| `community_points_place_bonus` | `035_community_points_rules.sql` |
| `community_points_rebuild` | `054_club_team_buckets.sql` |
| `community_points_summary` | `010_member_points_summary.sql` |
| `community_preserve_activity_player_key` | `038_player_merge_management.sql` |
| `community_progress_messages_from_activity` | `048_admin_progress_preview.sql` |
| `community_progress_sync_activity` | `055_team_results_with_points_only.sql` |
| `community_queue_shout_email_notification` | `012_shout_notifications_and_moderation.sql` |
| `community_recent_stats_activity` | `044_automatic_community_titles.sql` |
| `community_remove_friend` | `011_player_profiles_social.sql` |
| `community_remove_friend_by_player_key` | `016_social_profiles_and_progress_history.sql` |
| `community_remove_post` | `008_community_moderation.sql` |
| `community_request_guardian_link` | `009_account_guardians_avatars.sql` |
| `community_resolve_player_key` | `038_player_merge_management.sql` |
| `community_review_avatar` | `009_account_guardians_avatars.sql` |
| `community_set_junior_forum_enabled` | `009_account_guardians_avatars.sql` |
| `community_set_selected_title` | `042_member_title_unlocks.sql` |
| `community_set_shout_email_notifications` | `012_shout_notifications_and_moderation.sql` |
| `community_set_topic_locked` | `008_community_moderation.sql` |
| `community_set_topic_sticky` | `008_community_moderation.sql` |
| `community_stats_overview_activity` | `062_overview_event_clubs.sql` |
| `community_submit_avatar` | `009_account_guardians_avatars.sql` |
| `community_title_award_set_member` | `042_member_title_unlocks.sql` |
| `competition_ranking_score` | `030_score_based_competition_rankings.sql` |
| `competition_ranking_spreadsheet_place` | `046_spreadsheet_tie_break_rankings.sql` |
| `create_member_profile` | `004_show_names_unless_opted_out.sql` |
| `current_member_tool_grants` | `053_scoped_tool_access.sql` |
| `has_tool_grant` | `053_scoped_tool_access.sql` |
| `is_member_admin` | `001_member_access.sql` |
| `member_competition_stats` | `060_competition_stats_club.sql` |
| `member_leaderboard` | `011_player_profiles_social.sql` |
| `member_player_profiles` | `046_spreadsheet_tie_break_rankings.sql` |
| `member_team_player_match_stats` | `054_club_team_buckets.sql` |
| `member_team_stats` | `054_club_team_buckets.sql` |
| `my_competition_neighborhoods` | `046_spreadsheet_tie_break_rankings.sql` |
| `my_player_summary` | `001_member_access.sql` |
| `set_member_profile_updated_at` | `001_member_access.sql` |

99 functions/views indexed.
