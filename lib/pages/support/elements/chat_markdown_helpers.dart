import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:m3x_mesh/m3x_mesh.dart';
import 'package:geminilocal/parts/translator.dart';
import 'package:geminilocal/services/cloud_handoff_service.dart';

String dictOrDefault(Dictionary? dict, String key, String fallback) {
  if (dict == null) return fallback;
  if (!dict.dictionary.containsKey(dict.locale)) return fallback;
  final val = dict.value(key);
  if (val.isEmpty || val == '!!! $key' || val == key) {
    return fallback;
  }
  return val;
}

String senderOf(dynamic entry) {
  if (entry is Map) {
    return (entry['user'] ?? entry['sender'])?.toString() ?? '';
  }
  return '';
}

/// Builds the Material 3 `MarkdownStyleSheet` used for AI response bubbles.
MarkdownStyleSheet buildAiMarkdownStyleSheet(BuildContext context) {
  final theme = Theme.of(context);
  final colorScheme = theme.colorScheme;
  final codeStyle = (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
    fontFamily: 'monospace',
    fontSize: 12.5,
    color: colorScheme.onSurface,
    backgroundColor: Colors.transparent,
  );
  return MarkdownStyleSheet.fromTheme(theme).copyWith(
    a: TextStyle(
      color: colorScheme.primary,
      decoration: TextDecoration.underline,
      decorationColor: colorScheme.primary,
    ),
    code: codeStyle,
    codeblockPadding: const EdgeInsets.all(10),
    codeblockDecoration: BoxDecoration(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(
        color: colorScheme.outlineVariant.withValues(alpha: 0.35),
      ),
    ),
    blockquotePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    blockquoteDecoration: BoxDecoration(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(8),
      border: Border(
        left: BorderSide(
          color: colorScheme.primary,
          width: 3,
        ),
      ),
    ),
  );
}

/// Collects the triggering user prompt and up to 4 prior non-tool turns for Cloud Gemini handoff.
({String userPrompt, List<Map<String, dynamic>> priorTurns})
    extractTurnContextForHandoff(
  List conversation,
  int messageIndex,
  String lastUser,
) {
  String userPrompt = '';
  int priorLimit = -1;

  if (messageIndex >= conversation.length && lastUser.trim().isNotEmpty) {
    userPrompt = lastUser.trim();
    priorLimit = conversation.length;
    for (int idx = conversation.length - 1; idx >= 0; idx--) {
      final entry = conversation[idx];
      if (entry is! Map) continue;
      final sender = senderOf(entry);
      if (sender == 'User') {
        final msg = entry['message']?.toString().trim() ?? '';
        if (msg == userPrompt) {
          priorLimit = idx;
        }
        break;
      }
    }
  } else {
    final int startIdx = messageIndex < conversation.length
        ? messageIndex - 1
        : conversation.length - 1;
    for (int idx = startIdx; idx >= 0; idx--) {
      final entry = conversation[idx];
      if (entry is! Map) continue;
      if (senderOf(entry) == 'User') {
        final msg = entry['message']?.toString().trim() ?? '';
        if (msg.isNotEmpty) {
          userPrompt = msg;
          priorLimit = idx;
          break;
        }
      }
    }
  }

  if (userPrompt.isEmpty) {
    return (userPrompt: '', priorTurns: const <Map<String, dynamic>>[]);
  }

  final List<Map<String, dynamic>> reversedPrior = <Map<String, dynamic>>[];
  for (int idx = priorLimit - 1; idx >= 0 && reversedPrior.length < 4; idx--) {
    final entry = conversation[idx];
    if (entry is! Map) continue;
    final sender = senderOf(entry);
    if (sender != 'User' && sender != 'Gemini') continue;
    final msg = entry['message']?.toString().trim() ?? '';
    if (msg.isEmpty) continue;
    if (sender == 'Gemini' && M3xToolCallParser.extract(msg) != null) continue;
    reversedPrior.add(<String, dynamic>{
      'user': sender,
      'message': msg,
    });
  }

  return (
    userPrompt: userPrompt,
    priorTurns: reversedPrior.reversed.toList(),
  );
}

/// Opens a Material 3 Handoff Preview & Edit modal bottom sheet pre-filled with
/// the composed handoff payload, optionally enriching it asynchronously with an
/// in-character note from [generateNote] before copying or handing off to
/// Google Gemini.
Future<void> triggerGeminiHandoff({
  required BuildContext context,
  required Dictionary? dict,
  required String userPrompt,
  required List<Map<String, dynamic>> priorTurns,
  String? aiFailureText,
  Future<String?> Function(String prompt)? generateNote,
}) async {
  final String initialPayload = CloudHandoffService.buildHandoffPayload(
    userPrompt: userPrompt,
    priorTurns: priorTurns,
    aiFailureText: aiFailureText,
  );
  if (!context.mounted) return;

  final ({String action, String payload, Future<String>? handoffFuture})?
      result = await showModalBottomSheet<
          ({String action, String payload, Future<String>? handoffFuture})>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (BuildContext sheetContext) => _GeminiHandoffComposerSheet(
      dict: dict,
      initialPayload: initialPayload,
      userPrompt: userPrompt,
      priorTurns: priorTurns,
      aiFailureText: aiFailureText,
      generateNote: generateNote,
    ),
  );

  if (result == null || !context.mounted) return;

  if (result.action == 'copy_only') {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          dictOrDefault(
            dict,
            'handoff_copied_only',
            'Handoff note copied to clipboard',
          ),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return;
  }

  if (result.action == 'handoff') {
    final String outcome = await (result.handoffFuture ??
        CloudHandoffService.handoffToGemini(payload: result.payload));
    if (!context.mounted) return;
    await handleGeminiHandoffOutcome(
      context: context,
      dict: dict,
      outcome: outcome,
      payload: result.payload,
    );
  }
}

class _GeminiHandoffComposerSheet extends StatefulWidget {
  final Dictionary? dict;
  final String initialPayload;
  final String userPrompt;
  final List<Map<String, dynamic>> priorTurns;
  final String? aiFailureText;
  final Future<String?> Function(String prompt)? generateNote;

  const _GeminiHandoffComposerSheet({
    required this.dict,
    required this.initialPayload,
    required this.userPrompt,
    required this.priorTurns,
    required this.aiFailureText,
    required this.generateNote,
  });

  @override
  State<_GeminiHandoffComposerSheet> createState() =>
      _GeminiHandoffComposerSheetState();
}

class _GeminiHandoffComposerSheetState
    extends State<_GeminiHandoffComposerSheet> {
  late final TextEditingController _controller;
  bool _userEdited = false;
  bool _isComposing = false;
  bool _inCharacterReady = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialPayload);
    if (widget.generateNote != null) {
      _composeInCharacterAsync();
    }
  }

  Future<void> _composeInCharacterAsync() async {
    setState(() => _isComposing = true);
    try {
      final String composed =
          await CloudHandoffService.composeInCharacterHandoffPayload(
        userPrompt: widget.userPrompt,
        priorTurns: widget.priorTurns,
        aiFailureText: widget.aiFailureText,
        generateNote: widget.generateNote,
      );
      if (!mounted) return;
      if (!_userEdited &&
          composed.trim().isNotEmpty &&
          composed != widget.initialPayload) {
        _controller.value = TextEditingValue(
          text: composed,
          selection: TextSelection.collapsed(offset: composed.length),
        );
        setState(() {
          _isComposing = false;
          _inCharacterReady = true;
        });
      } else {
        setState(() => _isComposing = false);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isComposing = false);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _copyOnly() async {
    final String text = _controller.text.trim();
    if (text.isEmpty) return;
    HapticFeedback.lightImpact();
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {
      // Clipboard may be restricted on insecure HTTP LAN origins.
    }
    if (!mounted) return;
    Navigator.of(context).pop((
      action: 'copy_only',
      payload: text,
      handoffFuture: null,
    ));
  }

  void _copyAndOpenGemini() {
    final String text = _controller.text.trim();
    if (text.isEmpty) return;
    HapticFeedback.lightImpact();
    // Start handoff synchronously within the tap gesture so web browsers
    // preserve user activation when opening Gemini in a new tab.
    final Future<String> handoffFuture =
        CloudHandoffService.handoffToGemini(payload: text);
    Navigator.of(context).pop((
      action: 'handoff',
      payload: text,
      handoffFuture: handoffFuture,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final EdgeInsets viewInsets = MediaQuery.viewInsetsOf(context);
    final bool hasText = _controller.text.trim().isNotEmpty;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: scheme.secondaryContainer,
                  foregroundColor: scheme.onSecondaryContainer,
                  child: const Icon(Icons.auto_awesome_rounded, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        dictOrDefault(
                          widget.dict,
                          'handoff_tooltip',
                          'Ask Google Gemini',
                        ),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _inCharacterReady
                            ? dictOrDefault(
                                widget.dict,
                                'handoff_composer_ready',
                                'In-character note ready — review or edit before sending.',
                              )
                            : dictOrDefault(
                                widget.dict,
                                'handoff_composer_subtitle',
                                'Review or edit the handoff note before sending.',
                              ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: dictOrDefault(widget.dict, 'close', 'Close'),
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            if (_isComposing) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      dictOrDefault(
                        widget.dict,
                        'handoff_composing_note',
                        'Drafting in-character PAIOS handoff note…',
                      ),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              minLines: 5,
              maxLines: 10,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: theme.textTheme.bodyMedium,
              onChanged: (_) {
                if (!_userEdited) {
                  _userEdited = true;
                }
                setState(() {});
              },
              decoration: InputDecoration(
                filled: true,
                fillColor:
                    scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                hintText: dictOrDefault(
                  widget.dict,
                  'handoff_composer_hint',
                  'Edit the prompt to send to Google Gemini…',
                ),
                contentPadding: const EdgeInsets.all(14),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                    color: scheme.primary,
                    width: 1.5,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.end,
              children: [
                OutlinedButton.icon(
                  onPressed: hasText ? _copyOnly : null,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: Text(
                    dictOrDefault(
                      widget.dict,
                      'handoff_copy_only',
                      'Copy Only',
                    ),
                  ),
                ),
                FilledButton.icon(
                  onPressed: hasText ? _copyAndOpenGemini : null,
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: Text(
                    dictOrDefault(
                      widget.dict,
                      'handoff_copy_and_open',
                      'Copy & Open Gemini',
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Formats per-message TTFT, tok/s, and token count telemetry into a compact metadata string.
String? formatPerfStatsLabel(Map rawLine) {
  final dynamic rawTtft = rawLine['ttftMs'] ?? rawLine['ttft_ms'];
  final dynamic rawTokPerSec =
      rawLine['tokPerSec'] ?? rawLine['tokens_per_sec'];
  final dynamic rawTokenCount =
      rawLine['tokenCount'] ?? rawLine['token_count'];

  final int? ttftMs = rawTtft is num ? rawTtft.toInt() : null;
  final double? tokPerSec =
      rawTokPerSec is num ? rawTokPerSec.toDouble() : null;
  final int? tokenCount = rawTokenCount is num ? rawTokenCount.toInt() : null;

  final List<String> parts = <String>[];
  if (ttftMs != null && ttftMs >= 0) {
    parts.add('TTFT ${(ttftMs / 1000.0).toStringAsFixed(2)}s');
  }
  if (tokPerSec != null && tokPerSec > 0) {
    parts.add('${tokPerSec.toStringAsFixed(1)} tok/s');
  }
  if (tokenCount != null && tokenCount > 0) {
    parts.add('${tokenCount}t');
  }
  if (parts.isEmpty) return null;
  return parts.join(' • ');
}

final RegExp _thinkTagHintRegex = RegExp(
  r'</?(?:think|thought|reasoning)\s*>|<\|channel>\s*thought|<channel\|>|<\|(?:begin_of_thought|end_of_thought|/?thought)\|>',
  caseSensitive: false,
);
final RegExp _closedThinkBlockRegex = RegExp(
  r'<(?:think|thought|reasoning)\s*>([\s\S]*?)</(?:think|thought|reasoning)\s*>|'
  r'<\|channel>\s*thought([\s\S]*?)<channel\|>|'
  r'<\|begin_of_thought\|>([\s\S]*?)<\|end_of_thought\|>|'
  r'<\|thought\|>([\s\S]*?)<\|/thought\|>',
  caseSensitive: false,
);
final RegExp _openThinkTagRegex = RegExp(
  r'<(?:think|thought|reasoning)\s*>|<\|channel>\s*thought|<\|begin_of_thought\|>|<\|thought\|>',
  caseSensitive: false,
);
final RegExp _closeThinkTagRegex = RegExp(
  r'</(?:think|thought|reasoning)\s*>|<channel\|>|<\|end_of_thought\|>|<\|/thought\|>',
  caseSensitive: false,
);
final RegExp _leakedControlTokenRegex = RegExp(
  r'</?untrusted\s+tool\s+output>|<\|im_end\|>|<end_of_turn>|<\|eot_id\|>|<channel\|>|<\|channel>|<\|image>|<image\|>|<\|audio>|<audio\|>|<\|think\|>|<\|turn>|<turn\|>',
  caseSensitive: false,
);
final RegExp _toolCallStartMarkerRegex = RegExp(
  r'```(?:json|tool_call|tool_calls)?\s*(?:\{|\[|<|$)|'
  r'<tool_calls?\b[^>]*>|'
  r'<\|tool_call\b[^>]*>|'
  r'<function_call\b[^>]*>|'
  r'<\|call[:>]',
  caseSensitive: false,
);
final RegExp _toolCallJsonStartRegex = RegExp(
  r'''\{\s*["'](?:tool|name|method|function|app|tool_call|tool_calls)["']\s*:''',
);
final RegExp _leakedHintLineRegex = RegExp(
  r'\[Hint:[^\]]*\]',
  caseSensitive: false,
);

/// Removes leaked model wrapper/control tokens (e.g. `<|im_end|>`, `<channel|>`) from raw output.
String stripLeakedControlTokens(String raw) {
  if (raw.isEmpty || !raw.contains('<')) return raw;
  return raw.replaceAll(_leakedControlTokenRegex, '');
}

/// Extracts clean natural-language prose appearing before a tool call
/// payload (JSON object, fenced json block, or `tool_call` /
/// `tool_calls` block), stripping leaked `[Hint: ...]` lines and trailing
/// control tokens.
String extractToolCallPreamble(String rawMessage) {
  if (rawMessage.trim().isEmpty) return '';

  final String working = extractRetroactiveThoughts(rawMessage).answer;
  if (working.trim().isEmpty) return '';

  int cutIndex = working.length;

  final RegExpMatch? markerMatch =
      _toolCallStartMarkerRegex.firstMatch(working);
  if (markerMatch != null && markerMatch.start < cutIndex) {
    cutIndex = markerMatch.start;
  }

  final RegExpMatch? jsonKeyMatch =
      _toolCallJsonStartRegex.firstMatch(working);
  if (jsonKeyMatch != null && jsonKeyMatch.start < cutIndex) {
    cutIndex = jsonKeyMatch.start;
  }

  final int braceOnNewline = working.indexOf(RegExp(r'(?:^|\n)\s*\{'));
  if (braceOnNewline != -1) {
    final int bracePos = working.indexOf('{', braceOnNewline);
    if (bracePos != -1 && bracePos < cutIndex) {
      cutIndex = bracePos;
    }
  }

  if (cutIndex == working.length) {
    final int firstBrace = working.indexOf('{');
    if (firstBrace != -1) {
      cutIndex = firstBrace;
    }
  }

  if (cutIndex <= 0) return '';

  String preamble = working.substring(0, cutIndex);
  preamble = stripLeakedControlTokens(preamble);
  preamble = preamble.replaceAll(_leakedHintLineRegex, '');
  preamble = preamble.replaceAll(
    RegExp(r'(?:```[a-z_]*|<\/?[a-z_|]*)\s*$', caseSensitive: false),
    '',
  );
  preamble = preamble.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  return preamble;
}

/// Retroactively separates `<think>...</think>`, `<thought>...</thought>`,
/// `<reasoning>...</reasoning>`, `<|begin_of_thought|>...<|end_of_thought|>`,
/// `<|thought|>...<|/thought|>`, and Gemma 4 `<|channel>thought...<channel|>`
/// blocks (including orphan closing tags or unclosed opening tags) from
/// committed AI messages and strips stray leaked wrapper/control tokens.
({String? thoughts, String answer}) extractRetroactiveThoughts(String raw) {
  if (!raw.contains('<')) {
    return (thoughts: null, answer: raw);
  }
  if (!_thinkTagHintRegex.hasMatch(raw)) {
    return (thoughts: null, answer: stripLeakedControlTokens(raw));
  }

  final List<String> thoughtParts = <String>[];

  String remaining = raw.replaceAllMapped(_closedThinkBlockRegex, (Match m) {
    final String body = stripLeakedControlTokens(
      m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4) ?? '',
    ).trim();
    if (body.isNotEmpty) {
      thoughtParts.add(body);
    }
    return '';
  });

  final RegExpMatch? orphanClose = _closeThinkTagRegex.firstMatch(remaining);
  if (orphanClose != null) {
    final String before =
        stripLeakedControlTokens(remaining.substring(0, orphanClose.start))
            .trim();
    if (before.isNotEmpty) {
      thoughtParts.add(before);
    }
    remaining = remaining.substring(orphanClose.end);
  }

  final RegExpMatch? unclosedOpen = _openThinkTagRegex.firstMatch(remaining);
  if (unclosedOpen != null) {
    final String after =
        stripLeakedControlTokens(remaining.substring(unclosedOpen.end)).trim();
    if (after.isNotEmpty) {
      thoughtParts.add(after);
    }
    remaining = remaining.substring(0, unclosedOpen.start);
  }

  final String combinedThoughts = thoughtParts.join('\n\n').trim();
  final String cleanedAnswer = stripLeakedControlTokens(remaining).trim();
  return (
    thoughts: combinedThoughts.isNotEmpty ? combinedThoughts : null,
    answer: cleanedAnswer,
  );
}

/// Displays user feedback for a [CloudHandoffService.handoffToGemini] outcome,
/// including a fallback copy dialog when browser clipboard access is blocked
/// on insecure HTTP LAN origins (`'web_no_clipboard'`).
Future<void> handleGeminiHandoffOutcome({
  required BuildContext context,
  required Dictionary? dict,
  required String outcome,
  required String payload,
}) async {
  if (!context.mounted) return;
  if (outcome == 'web') {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          dictOrDefault(
            dict,
            'handoff_web_copied',
            'Prompt copied — paste it into Google Gemini',
          ),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  } else if (outcome == 'web_no_clipboard') {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final scheme = theme.colorScheme;
        return AlertDialog(
          title: Text(
            dictOrDefault(
              dict,
              'handoff_web_copy_title',
              'Copy prompt for Google Gemini',
            ),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  dictOrDefault(
                    dict,
                    'handoff_web_copy_desc',
                    'Browser clipboard is restricted on local HTTP connections. Copy the prompt below and paste it into Google Gemini.',
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        payload,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                dictOrDefault(dict, 'close', 'Close'),
              ),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: Text(
                dictOrDefault(
                  dict,
                  'handoff_open_gemini',
                  'Open Google Gemini',
                ),
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                CloudHandoffService.openGeminiWeb();
              },
            ),
          ],
        );
      },
    );
  } else if (outcome == 'failed') {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          dictOrDefault(
            dict,
            'handoff_failed',
            'Could not open Google Gemini',
          ),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

/// Formats an epoch-ms [int], numeric/ISO [String], or [DateTime] into a
/// localized relative time string (e.g. `"just now"`, `"5 minutes ago"`).
String formatTimeAgo(dynamic time, [Dictionary? dict]) {
  late DateTime pastTimestamp;
  if (time is int) {
    pastTimestamp = DateTime.fromMillisecondsSinceEpoch(time);
  } else if (time is String) {
    final parsedInt = int.tryParse(time.trim());
    if (parsedInt != null) {
      pastTimestamp = DateTime.fromMillisecondsSinceEpoch(parsedInt);
    } else {
      final parsedDt = DateTime.tryParse(time.trim());
      if (parsedDt == null) return '';
      pastTimestamp = parsedDt;
    }
  } else if (time is DateTime) {
    pastTimestamp = time;
  } else {
    return '';
  }

  final Duration difference = DateTime.now().difference(pastTimestamp);
  final int seconds = difference.inSeconds.abs();
  final int minutes = difference.inMinutes.abs();
  final int hours = difference.inHours.abs();
  final int days = difference.inDays.abs();

  if (seconds < 60) {
    return dictOrDefault(dict, 'just_now', 'just now');
  }

  final int value;
  final String singularKey;
  final String singularFallback;
  final String pluralKey;
  final String pluralFallback;

  if (minutes < 60) {
    value = minutes;
    singularKey = 'minute_singular';
    singularFallback = dictOrDefault(dict, 'minute', 'minute');
    pluralKey = 'minutes_plural';
    pluralFallback = dictOrDefault(dict, 'minutes', 'minutes');
  } else if (hours < 24) {
    value = hours;
    singularKey = 'hour_singular';
    singularFallback = dictOrDefault(dict, 'hour', 'hour');
    pluralKey = 'hours_plural';
    pluralFallback = dictOrDefault(dict, 'hours', 'hours');
  } else if (days < 30) {
    value = days;
    singularKey = 'day_singular';
    singularFallback = dictOrDefault(dict, 'day', 'day');
    pluralKey = 'days_plural';
    pluralFallback = dictOrDefault(dict, 'days', 'days');
  } else if (days < 365) {
    value = (days / 30).round();
    singularKey = 'month_singular';
    singularFallback = dictOrDefault(dict, 'month', 'month');
    pluralKey = 'months_plural';
    pluralFallback = dictOrDefault(dict, 'months', 'months');
  } else {
    value = (days / 365).round();
    singularKey = 'year_singular';
    singularFallback = dictOrDefault(dict, 'year', 'year');
    pluralKey = 'years_plural';
    pluralFallback = dictOrDefault(dict, 'years', 'years');
  }

  final String unit = value == 1
      ? dictOrDefault(dict, singularKey, singularFallback)
      : dictOrDefault(dict, pluralKey, pluralFallback);
  final String agoLabel = dictOrDefault(dict, 'ago', 'ago');
  return '$value $unit $agoLabel';
}
