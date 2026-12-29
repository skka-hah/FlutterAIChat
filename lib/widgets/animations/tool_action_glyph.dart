import 'action_mark.dart';

/// Resolve the same artwork in a live status, a compact preview and a result.
/// Tool identity comes from the execution record, never from localised labels.
ActionGlyph toolActionGlyph(String? toolName) => switch (toolName?.trim()) {
      'web_search' => ActionGlyph.webSearch,
      'fetch_webpage' => ActionGlyph.webpage,
      'image_search' => ActionGlyph.imageSearch,
      'generate_image' => ActionGlyph.imageGeneration,
      'search_chat_history' => ActionGlyph.history,
      'LS' => ActionGlyph.folder,
      'Glob' => ActionGlyph.findFile,
      'Grep' => ActionGlyph.grep,
      'Read' => ActionGlyph.read,
      'Write' => ActionGlyph.write,
      'Edit' => ActionGlyph.edit,
      'Delete' => ActionGlyph.delete,
      'skill' || 'create_skill' => ActionGlyph.skill,
      'ask_user_question' => ActionGlyph.question,
      'create_visualization__guideline' ||
      'create_application__guideline' =>
        ActionGlyph.artifactGuide,
      'create_visualization' || 'create_application' => ActionGlyph.artifact,
      'create_reminder' => ActionGlyph.reminder,
      'create_calendar_event' || 'create_personal_task' => ActionGlyph.calendar,
      'share_result' => ActionGlyph.share,
      _ => ActionGlyph.tool,
    };
