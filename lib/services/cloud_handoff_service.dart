import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MethodChannel, MissingPluginException;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Handles detecting on-device AI limitations and handing off a prompt (with
/// compact conversation context) to Gemini in the cloud.
class CloudHandoffService {
  CloudHandoffService._();

  static const MethodChannel _serverChannel =
      MethodChannel('page.puzzak.paios/server');

  static final Uri _geminiWebUri = Uri.parse('https://gemini.google.com/app');

  static const int _longResponseThreshold = 900;
  static const int _longResponsePrefixLength = 220;
  static const int _maxContextTurns = 4;
  static const int _maxContextChars = 900;
  static const int _maxAiFailureChars = 350;

  static final List<RegExp> _inabilityPatterns = <RegExp>[
    RegExp(
      r"\bi\s+(?:don't|do not|cannot|can't)\s+have\s+(?:access to|real-time|live|current|up-to-date|internet)\b",
      caseSensitive: false,
    ),
    RegExp(
      r"\bi\s+(?:cannot|can't|am unable to|am not able to)\s+(?:access|browse|search|fetch|retrieve|verify|answer|help with|provide|complete|fulfill|perform)\b",
      caseSensitive: false,
    ),
    RegExp(
      r'\b(?:my\s+|the\s+)?knowledge cutoff\b',
      caseSensitive: false,
    ),
    RegExp(
      r'\b(?:beyond|outside)\s+my\s+(?:capabilities|knowledge|ability|scope)\b',
      caseSensitive: false,
    ),
    RegExp(
      r'\bno internet\s+(?:access|connection)\b',
      caseSensitive: false,
    ),
    RegExp(
      r"\b(?:cannot|can't|unable to)\s+find\b.*\b(?:try indexing it yourself|not indexed)\b",
      caseSensitive: false,
      dotAll: true,
    ),
    RegExp(
      r'\b(?:aicore|model)\s+(?:is\s+)?(?:unavailable|busy|failed|error)\b',
      caseSensitive: false,
    ),
  ];

  static final RegExp _aiSelfReferencePattern = RegExp(
    r'\bas an?\s+(?:on-device\s+|local\s+)?(?:ai\s+language\s+model|ai|language\s+model)\b',
    caseSensitive: false,
  );

  static final RegExp _genericInabilityPattern = RegExp(
    r"\b(?:cannot|can't|unable|don't have|do not have)\b",
    caseSensitive: false,
  );

  /// Returns `true` when [aiText] indicates an on-device error, refusal,
  /// knowledge cutoff, or web/real-time access limitation where handing off
  /// to cloud Gemini would be helpful.
  static bool shouldSuggestCloudHandoff({
    required String aiText,
    bool isError = false,
  }) {
    if (isError) return true;

    final String text = aiText.trim().toLowerCase();
    if (text.isEmpty) return false;

    if (text.length > _longResponseThreshold) {
      final String prefix = text.substring(0, _longResponsePrefixLength);
      return _matchesInability(prefix);
    }

    return _matchesInability(text);
  }

  static bool _matchesInability(String text) {
    for (final RegExp pattern in _inabilityPatterns) {
      if (pattern.hasMatch(text)) return true;
    }
    if (_aiSelfReferencePattern.hasMatch(text) &&
        _genericInabilityPattern.hasMatch(text)) {
      return true;
    }
    return false;
  }

  /// Builds a clean handoff payload containing [userPrompt] and, when
  /// available, up to the last 4 non-empty User/Gemini turns from [priorTurns]
  /// (capped at ~900 characters) and/or a compact excerpt of [aiFailureText]
  /// (capped at 350 characters).
  static String buildHandoffPayload({
    required String userPrompt,
    List<Map<String, dynamic>> priorTurns = const <Map<String, dynamic>>[],
    String? aiFailureText,
  }) {
    final String trimmedPrompt = userPrompt.trim();

    final String rawAiText = (aiFailureText ?? '').trim();
    final String aiExcerpt;
    if (rawAiText.isEmpty || _isRawToolJson(rawAiText)) {
      aiExcerpt = '';
    } else if (rawAiText.length > _maxAiFailureChars) {
      aiExcerpt =
          '${rawAiText.substring(0, _maxAiFailureChars - 1).trimRight()}…';
    } else {
      aiExcerpt = rawAiText;
    }

    final List<({String label, String text})> validTurns =
        <({String label, String text})>[];

    for (final Map<String, dynamic> turn in priorTurns) {
      final String rawSender =
          (turn['sender'] ?? turn['user'] ?? '').toString().trim();
      final String senderLower = rawSender.toLowerCase();

      final String? label;
      if (senderLower == 'user') {
        label = 'User';
      } else if (senderLower == 'gemini' || senderLower == 'assistant') {
        label = 'Assistant';
      } else {
        label = null;
      }
      if (label == null) continue;

      final String rawText =
          (turn['text'] ?? turn['message'] ?? '').toString().trim();
      if (rawText.isEmpty || _isRawToolJson(rawText)) continue;

      validTurns.add((label: label, text: rawText));
    }

    String contextBlock = '';
    if (validTurns.isNotEmpty) {
      final List<({String label, String text})> recent =
          validTurns.length > _maxContextTurns
              ? validTurns.sublist(validTurns.length - _maxContextTurns)
              : validTurns;

      final List<String> keptReversed = <String>[];
      int usedChars = 0;

      for (int i = recent.length - 1; i >= 0; i--) {
        final ({String label, String text}) entry = recent[i];
        final String line = '${entry.label}: ${entry.text}';
        final int separatorCost = keptReversed.isEmpty ? 0 : 1;
        final int available = _maxContextChars - usedChars - separatorCost;

        if (available <= 0) break;

        if (line.length <= available) {
          keptReversed.add(line);
          usedChars += line.length + separatorCost;
        } else if (available >= 24) {
          keptReversed.add('${line.substring(0, available - 3)}...');
          usedChars = _maxContextChars;
          break;
        } else {
          break;
        }
      }

      if (keptReversed.isNotEmpty) {
        contextBlock = keptReversed.reversed.join('\n');
      }
    }

    if (contextBlock.isEmpty && aiExcerpt.isEmpty) {
      return trimmedPrompt;
    }

    final List<String> sections = <String>[
      'Escalated from PAIOS (on-device Gemini Nano).',
    ];
    if (contextBlock.isNotEmpty) {
      sections.add('Context from previous turns:\n$contextBlock');
    }
    sections.add('Question:\n$trimmedPrompt');
    if (aiExcerpt.isNotEmpty) {
      sections.add('On-device reply:\n$aiExcerpt');
      sections.add('Please provide a complete, accurate answer.');
    }

    return sections.join('\n\n');
  }

  /// Sends [payload] to the Gemini app on Android (falling back to the system
  /// share sheet or web) or copies it to the clipboard and opens Gemini on the
  /// web for other platforms.
  ///
  /// Returns `'gemini'`, `'chooser'`, `'web'`, `'web_no_clipboard'`, or
  /// `'failed'`.
  static Future<String> handoffToGemini({required String payload}) async {
    final String trimmed = payload.trim();
    if (trimmed.isEmpty) return 'failed';

    if (kIsWeb) {
      return _handoffViaWeb(trimmed);
    }

    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        final String? result = await _serverChannel.invokeMethod<String>(
          'handoffToGemini',
          <String, dynamic>{'text': trimmed},
        );
        if (result == 'gemini' || result == 'chooser') {
          return result!;
        }
      } on MissingPluginException {
        // Fall through to SharePlus / web fallback.
      } catch (_) {
        // Fall through to SharePlus / web fallback.
      }

      try {
        await SharePlus.instance.share(ShareParams(text: trimmed));
        return 'chooser';
      } catch (_) {
        return _handoffViaWeb(trimmed);
      }
    }

    return _handoffViaWeb(trimmed);
  }

  /// Opens Google Gemini on the web in an external browser/tab.
  static Future<bool> openGeminiWeb() async {
    try {
      return await launchUrl(
        _geminiWebUri,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  /// Launches Gemini web synchronously before awaiting clipboard copy so
  /// browsers preserve the user-activation gesture and do not block the popup.
  static Future<String> _handoffViaWeb(String text) async {
    // Initiate launchUrl synchronously before any await so web browsers
    // preserve the user activation gesture and do not popup-block Gemini.
    Future<bool> launchFuture;
    try {
      launchFuture = launchUrl(
        _geminiWebUri,
        mode: LaunchMode.externalApplication,
      ).catchError((_) => false);
    } catch (_) {
      launchFuture = Future<bool>.value(false);
    }

    bool copied = false;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      copied = true;
    } catch (_) {
      copied = false;
    }

    bool launched = false;
    try {
      launched = await launchFuture;
    } catch (_) {
      launched = false;
    }

    if (copied) {
      return 'web';
    }
    if (launched) {
      return 'web_no_clipboard';
    }
    return 'failed';
  }

  static bool _isRawToolJson(String text) {
    final bool looksJson = (text.startsWith('{') && text.endsWith('}')) ||
        (text.startsWith('[') && text.endsWith(']'));
    if (!looksJson) return false;
    try {
      final dynamic decoded = jsonDecode(text);
      return decoded is Map || decoded is List;
    } catch (_) {
      return false;
    }
  }
}
