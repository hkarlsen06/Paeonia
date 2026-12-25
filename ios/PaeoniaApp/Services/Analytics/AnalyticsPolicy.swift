import Foundation

/// Keep new features, private actions and identifiers out of analytics by default.
/// Event names must come from this local catalog, even on failed requests.
nonisolated enum AnalyticsPolicy {
    static let functions: Set<String> = [
        "boardGames:ensure_board_game", "boardGames:get_board_game_history",
        "boardGames:get_board_game_marks", "boardGames:get_board_games", "boardGames:make_move",
        "boardGames:set_board_game_mark", "boardGames:start_rematch", "calls:answer_call",
        "calls:decline_call", "calls:end_call", "calls:get_call_context", "calls:get_live_call",
        "calls:get_ring_outcome", "calls:ring_reached", "calls:start_call",
        "chatPresence:get_chat_presence", "chatPresence:mark_daily_answer_seen",
        "chatPresence:mark_thread_read", "consensio:ensure_consensio_game", "consensio:get_consensio",
        "consensio:get_consensio_history", "consensio:guess_consensio_spot",
        "consensio:mark_consensio_reveal_seen", "consensio:place_consensio_spot",
        "countdowns:delete_countdown", "countdowns:get_countdowns", "countdowns:save_countdown",
        "countdowns:set_birthday", "daily:get_daily_answer_history_details",
        "daily:get_daily_challenge_snapshot", "daily:get_daily_questions_history",
        "daily:get_today_daily_challenge_snapshot", "daily:set_daily_draft",
        "daily:shuffle_daily_question_snapshot", "daily:start_daily_challenge_snapshot",
        "daily:submit_daily_answer", "drawAndGuess:ensure_draw_and_guess_game",
        "drawAndGuess:get_draw_and_guess", "drawAndGuess:get_draw_and_guess_history",
        "drawAndGuess:get_draw_and_guess_history_round", "drawAndGuess:get_draw_and_guess_records",
        "drawAndGuess:give_up_round", "drawAndGuess:mark_round_result_seen", "drawAndGuess:mark_round_seen",
        "drawAndGuess:pick_draw_word", "drawAndGuess:reopen_drawing", "drawAndGuess:submit_drawing",
        "drawAndGuess:submit_guess", "exquisiteCorpse:ensure_exquisite_corpse_game",
        "exquisiteCorpse:get_exquisite_corpse", "exquisiteCorpse:get_exquisite_corpse_figure",
        "exquisiteCorpse:get_exquisite_corpse_history", "exquisiteCorpse:mark_exquisite_corpse_reveal_seen",
        "exquisiteCorpse:submit_exquisite_corpse_part", "favorites:get_favorite_summaries",
        "favorites:list_favorites", "favorites:set_favorite", "firstDay:save_first_day_answer",
        "firstDay:save_first_day_drawing", "firstDay:set_first_day_started_on",
        "firstDay:start_first_day_draft", "games:get_games_overview", "games:hide_waiting_game",
        "games:mark_game_settings_seen", "games:mark_waiting_games_seen", "games:send_game_invite",
        "games:set_game_settings", "guessMySpot:delete_guess_my_spot_round",
        "guessMySpot:ensure_guess_my_spot_game", "guessMySpot:get_guess_my_spot",
        "guessMySpot:get_guess_my_spot_history", "guessMySpot:mark_guess_my_spot_reveal_seen",
        "guessMySpot:send_guess_my_spot_photo", "guessMySpot:submit_guess_my_spot_guess",
        "hearts:get_hearts", "hearts:mark_hearts_seen", "hearts:send_hearts", "letters:delete_letter",
        "letters:edit_letter", "letters:get_letter_delivery_options", "letters:get_letters",
        "letters:get_older_letters", "letters:open_letter", "letters:send_letter",
        "locationAsk:ask_for_location", "locationAsk:decline_location_ask", "locationAsk:get_location_ask",
        "memories:attach_memory_media", "memories:create_memory", "memories:delete_memory_note",
        "memories:get_memories", "memories:hide_memory", "memories:remove_memory_media",
        "memories:set_memory_place", "memories:update_memory", "memories:upsert_memory_note",
        "mindMeld:count_mind_meld_round", "mindMeld:get_mind_meld", "mindMeld:get_mind_meld_history",
        "mindMeld:lock_mind_meld_word", "mindMeld:mark_mind_meld_end_seen",
        "mindMeld:mark_mind_meld_reveal_seen", "mindMeld:restart_mind_meld",
        "mindMeld:start_mind_meld_game", "piccante:ensure_piccante_game", "piccante:get_piccante",
        "reactions:get_reactions", "reactions:set_reaction", "recap:ensure_anniversary_recap",
        "recap:get_recap_moments", "recap:get_recaps", "stories:delete_story", "stories:get_stories",
        "stories:mark_story_seen", "stories:post_story", "stories:set_note", "storyChain:add_story_line",
        "storyChain:ensure_story_chain_game", "storyChain:get_story_chain",
        "storyChain:get_story_chain_history", "storyChain:get_story_chain_story",
        "storyChain:mark_story_seen", "storyChain:name_story", "storyChain:start_story", "talk:answer_talk",
        "talk:ask_to_talk", "threads:act_on_view_once_message", "threads:create_couple_thread_with_message",
        "threads:create_daily_question_thread_with_message", "threads:create_game_thread_with_message",
        "threads:create_memory_thread_with_message", "threads:create_story_thread_with_message",
        "threads:delete_thread_message", "threads:edit_thread_message", "threads:get_conversation_threads",
        "threads:get_thread_messages", "threads:send_thread_message", "widget:get_widget_canvas",
        "widget:get_widget_drawing_revisions", "widget:submit_widget_drawing_revision",
    ]

    static let screens: Set<String> = [
        "connect_four_history", "connect_four_replay", "consensio_history", "consensio_history_detail",
        "couple_chat", "couple_date_editor", "daily_answer", "daily_chat", "dots_and_boxes_history",
        "dots_and_boxes_replay", "draw_and_guess_history", "draw_and_guess_history_detail",
        "drawing_history", "exquisite_corpse_history", "exquisite_corpse_history_detail",
        "first_day_ending", "game_connect_four", "game_consensio", "game_conversation",
        "game_dots_and_boxes", "game_draw_and_guess", "game_exquisite_corpse", "game_guess_my_spot",
        "game_ludo", "game_mind_meld", "game_piccante", "game_story_chain", "game_ultimate_tic_tac_toe",
        "games", "games_intro", "games_settings", "guess_my_spot_history", "guess_my_spot_round",
        "inviter_setup", "location_primer", "ludo_history", "ludo_replay", "mark_editor", "memories",
        "memories_map", "memory_comments", "memory_detail", "mind_meld_history", "mind_meld_history_detail",
        "pairing_celebration", "partner_contact_primer", "partner_contact_primer_after_call",
        "post_pairing_drawingLanded", "post_pairing_gift", "post_pairing_widgetNudge", "privacy_safety",
        "problem_report", "push_primer", "push_primer_waiting", "question_time_primer", "questions",
        "recap", "relationship_timeline", "search", "settings", "settings_app_lock", "settings_dates",
        "settings_licences", "settings_notifications", "settings_partner_nickname", "settings_profile",
        "settings_purchases", "share_sheet", "start_date_editor", "stories_archive", "story_chain_dare",
        "story_chain_history", "story_chain_history_detail", "story_composer", "story_note",
        "story_replies", "story_viewer", "streak_detail", "streak_milestone", "streak_restore", "topic",
        "topic_answer", "topic_round", "topic_round_picker", "topics", "ultimate_tic_tac_toe_history",
        "ultimate_tic_tac_toe_replay", "us", "visit_detail", "widget_drawing",
    ]

    /// Only touch the SDK's project folder. Do not enable uploads if it could
    /// contain diagnostics written before the app started protecting them.
    static func clearQueue(support: URL, caches: URL, projectKey: String) throws {
        guard projectKey.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let folders = [
            support.appending(path: projectKey),
            caches.appending(path: "com.plausiblelabs.crashreporter.data")
        ]
        for folder in folders {
            do {
                try FileManager.default.removeItem(at: folder)
            } catch CocoaError.fileNoSuchFile {
                continue
            }
        }
    }
}
