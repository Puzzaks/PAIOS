import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;

/// Bridges Flutter chat sessions to Android's native Bubbles API via the
/// `page.puzzak.paios/server` MethodChannel.
class ChatBubbleService {
  ChatBubbleService._();

  static const MethodChannel _serverChannel =
      MethodChannel('page.puzzak.paios/server');

  static const int _maxRecentMessages = 12;

  /// Android Bubbles are only supported on native Android builds.
  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Requests Android to pop out the specified chat as a system chat bubble.
  static Future<({bool ok, String? reason})> popOutChatBubble({
    required String chatId,
    required String chatTitle,
    required List<Map<String, dynamic>> recentMessages,
  }) async {
    if (!isSupported) {
      return (ok: false, reason: 'unsupported');
    }

    final List<Map<String, String>> filtered = <Map<String, String>>[];
    for (final Map<String, dynamic> msg in recentMessages) {
      final String rawSender =
          (msg['sender'] ?? msg['user'] ?? '').toString().trim();
      final String senderLower = rawSender.toLowerCase();

      final String? normalizedSender;
      if (senderLower == 'user') {
        normalizedSender = 'User';
      } else if (senderLower == 'gemini' || senderLower == 'assistant') {
        normalizedSender = 'Gemini';
      } else {
        normalizedSender = null;
      }
      if (normalizedSender == null) continue;

      final String text =
          (msg['text'] ?? msg['message'] ?? '').toString().trim();
      if (text.isEmpty || _isRawToolJson(text)) continue;

      filtered.add(<String, String>{
        'sender': normalizedSender,
        'text': text,
      });
    }

    final List<Map<String, String>> trimmedMessages =
        filtered.length > _maxRecentMessages
            ? filtered.sublist(filtered.length - _maxRecentMessages)
            : filtered;

    final String messagesJson = jsonEncode(trimmedMessages);
    final String safeTitle =
        chatTitle.trim().isEmpty ? 'PAIOS' : chatTitle.trim();

    try {
      final Map<String, dynamic>? res =
          await _serverChannel.invokeMapMethod<String, dynamic>(
        'popOutChatBubble',
        <String, dynamic>{
          'chatId': chatId,
          'chatTitle': safeTitle,
          'messagesJson': messagesJson,
        },
      );
      return (
        ok: res?['ok'] == true,
        reason: res?['reason']?.toString(),
      );
    } catch (e) {
      return (ok: false, reason: e.toString());
    }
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
