import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';

/// Horizontal autocomplete chip strip for inserting `@server` MCP mentions
/// into the chat composer prompt.
class McpMentionStrip extends StatelessWidget {
  static final RegExp _mentionTokenPattern = RegExp(r'(?:^|\s)@([^\s@]*)$');

  final PaiosChatController engine;
  final FocusNode promptFocusNode;
  final bool isCompactHeight;
  final bool aiCoreUnavailable;

  const McpMentionStrip({
    super.key,
    required this.engine,
    required this.promptFocusNode,
    required this.isCompactHeight,
    required this.aiCoreUnavailable,
  });

  String _slugifyMentionToken(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }

  /// Replaces the active `@query` token at the cursor with the selected MCP server handle.
  void _insertMcpMention({
    required int mentionStart,
    required int cursor,
    required ({String id, String name, String description}) server,
  }) {
    final String text = engine.prompt.text;
    if (mentionStart < 0 || cursor < mentionStart || cursor > text.length) {
      return;
    }
    final String trimmedName = server.name.trim();
    final String mentionHandle =
        trimmedName.isEmpty || RegExp(r'\s').hasMatch(trimmedName)
            ? server.id
            : trimmedName;
    final String insertion = '@$mentionHandle ';
    final String nextText = text.replaceRange(mentionStart, cursor, insertion);
    final int nextCursor = mentionStart + insertion.length;
    HapticFeedback.selectionClick();
    engine.prompt.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCursor),
    );
    if (!promptFocusNode.hasFocus) {
      promptFocusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (aiCoreUnavailable ||
        engine.isLoading ||
        engine.isGenerating ||
        engine.isContinuing) {
      return const SizedBox.shrink();
    }
    final List<({String id, String name, String description})> targets =
        engine.enabledMcpMentionTargets;
    if (targets.isEmpty) {
      return const SizedBox.shrink();
    }

    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: engine.prompt,
      builder: (context, value, _) {
        final TextSelection selection = value.selection;
        if (!selection.isValid || !selection.isCollapsed) {
          return const SizedBox.shrink();
        }
        final int cursor = selection.baseOffset;
        final String text = value.text;
        if (cursor <= 0 || cursor > text.length) {
          return const SizedBox.shrink();
        }
        final String prefix = text.substring(0, cursor);
        final RegExpMatch? match = _mentionTokenPattern.firstMatch(prefix);
        if (match == null) {
          return const SizedBox.shrink();
        }

        final String query = match.group(1) ?? '';
        final int mentionStart = cursor - query.length - 1;
        if (mentionStart < 0 || text[mentionStart] != '@') {
          return const SizedBox.shrink();
        }

        final String normalizedQuery = query.toLowerCase();
        final String slugQuery = _slugifyMentionToken(query);
        final List<({String id, String name, String description})> matches =
            normalizedQuery.isEmpty
                ? targets
                : targets.where((server) {
                    final String idLower = server.id.toLowerCase();
                    final String nameLower = server.name.toLowerCase();
                    final String nameSlug = _slugifyMentionToken(server.name);
                    return idLower.contains(normalizedQuery) ||
                        nameLower.contains(normalizedQuery) ||
                        nameSlug.contains(normalizedQuery) ||
                        (slugQuery.isNotEmpty && nameSlug.contains(slugQuery));
                  }).toList(growable: false);

        if (matches.isEmpty) {
          return const SizedBox.shrink();
        }

        return Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            isCompactHeight ? 2 : 4,
            16,
            0,
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              key: const ValueKey<String>('chat_mcp_mention_strip'),
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < matches.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    ActionChip(
                      key: ValueKey<String>(
                        'chat_mcp_mention_chip_${matches[i].id}',
                      ),
                      avatar: Icon(
                        Icons.hub_outlined,
                        size: 16,
                        color: scheme.onSecondaryContainer,
                      ),
                      label: Text('@${matches[i].name}'),
                      labelStyle: textTheme.labelMedium?.copyWith(
                        color: scheme.onSecondaryContainer,
                        fontWeight: FontWeight.w500,
                      ),
                      tooltip: matches[i].description.trim().isNotEmpty
                          ? matches[i].description
                          : null,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      backgroundColor:
                          scheme.secondaryContainer.withValues(alpha: 0.65),
                      side: BorderSide(color: scheme.outlineVariant),
                      onPressed: () => _insertMcpMention(
                        mentionStart: mentionStart,
                        cursor: cursor,
                        server: matches[i],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
