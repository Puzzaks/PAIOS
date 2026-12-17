import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/services/demo_ai_service.dart';
import 'package:m3x_mesh/m3x_mesh.dart';

void main() {
  group('PaiosDemoService.buildMockModelInfo', () {
    test('returns complete Nano v4 demo schema with active variant', () {
      final info = PaiosDemoService.buildMockModelInfo(
        releaseStage: 'preview',
        preference: 'fast',
      );

      expect(info['version'], 'Demo Sim (Nano v4)');
      expect(info['baseModelName'], 'gemini-nano-demo-v4');
      expect(info['isNanoV4'], isTrue);
      expect(info['isThinkingModeAvailable'], isTrue);
      expect(info['isSystemPromptAvailable'], isTrue);
      expect(info['status'], 'available');
      expect(info['statusCode'], 3);
      expect(info['available'], isTrue);
      expect(info['hasAnySupportedModel'], isTrue);
      expect(info['hasAnyAvailableModel'], isTrue);
      expect(info['deviceModel'], isA<String>());
      expect((info['deviceModel'] as String).isNotEmpty, isTrue);
      expect(info['osVersion'], isA<String>());
      expect((info['osVersion'] as String).isNotEmpty, isTrue);

      final variants = info['modelVariants'] as List<dynamic>;
      expect(variants.length, 4);

      final activeVariants = variants
          .whereType<Map<String, dynamic>>()
          .where((v) => v['isActive'] == true)
          .toList();
      expect(activeVariants.length, 1);
      expect(activeVariants.first['releaseStage'], 'preview');
      expect(activeVariants.first['preference'], 'fast');
    });

    test('normalizes unknown stage and preference safely', () {
      final info = PaiosDemoService.buildMockModelInfo(
        releaseStage: 'unknown',
        preference: 'invalid',
      );

      expect(info['releaseStage'], 'stable');
      expect(info['preference'], 'full');
    });
  });

  group('PaiosDemoService.buildDemoSeedChats', () {
    test('creates 4 valid conversations covering pinned, markdown, tool+thought, and archived', () {
      final chats = PaiosDemoService.buildDemoSeedChats(
        now: DateTime(2026, 11, 20, 12, 0),
      );

      expect(chats.length, 4);

      final entries = chats.values.cast<Map<String, dynamic>>().toList();

      // Verify common ChatRepository schema fields
      for (final chat in entries) {
        expect(chat['name'], isA<String>());
        expect((chat['name'] as String).isNotEmpty, isTrue);
        expect(chat['tokens'], isA<String>());
        expect(int.tryParse(chat['tokens'] as String), greaterThan(0));
        expect(chat['messageCount'], isA<int>());
        expect(chat['pinned'], isA<bool>());
        expect(chat['isArchived'], isA<bool>());
        expect(chat['promptId'], 'system_default');
        expect(chat['created'], isA<String>());
        expect(chat['updated'], isA<String>());

        final history = jsonDecode(chat['history'] as String) as List<dynamic>;
        expect(history.length, chat['messageCount']);
      }

      // 1. Pinned short Q&A introducing adaptive breakpoints
      final pinned = entries.where((c) => c['pinned'] == true).toList();
      expect(pinned.length, 1);
      expect(pinned.first['isArchived'], isFalse);
      final pinnedHistoryText = pinned.first['history'] as String;
      expect(pinnedHistoryText, contains('< 680dp'));
      expect(pinnedHistoryText, contains('680–960dp'));
      expect(pinnedHistoryText, contains('>= 960dp'));

      // 2. Archived chat
      final archived = entries.where((c) => c['isArchived'] == true).toList();
      expect(archived.length, 1);
      expect(archived.first['pinned'], isFalse);

      // 3. Long multi-turn Markdown stress-test chat (6+ turns)
      final markdownChat = entries.firstWhere(
        (c) => (c['name'] as String).contains('Markdown'),
      );
      final markdownHistory =
          jsonDecode(markdownChat['history'] as String) as List<dynamic>;
      expect(markdownHistory.length, greaterThanOrEqualTo(6));
      final markdownJoined = markdownHistory
          .map((m) => (m as Map)['message'].toString())
          .join('\n');
      expect(markdownJoined, contains('## '));
      expect(markdownJoined, contains('| :--- |'));
      expect(markdownJoined, contains('```dart'));
      expect(markdownJoined, contains('```json'));
      expect(markdownJoined, contains('1. '));
      expect(markdownJoined, contains('- '));
      expect(markdownJoined, contains('> '));
      expect(markdownJoined.toLowerCase(), contains('lorem ipsum'));

      // 4. Thought-Process + Tool-Call chat
      final toolChat = entries.firstWhere(
        (c) => (c['name'] as String).contains('Tool'),
      );
      final toolHistory =
          jsonDecode(toolChat['history'] as String) as List<dynamic>;
      expect(toolHistory.length, 4);

      final toolCallMsg = toolHistory[1] as Map<String, dynamic>;
      expect(toolCallMsg['user'], 'Gemini');
      expect((toolCallMsg['thoughtProcess'] as String).isNotEmpty, isTrue);
      final parsedTool = M3xToolCallParser.extract(toolCallMsg['message'] as String);
      expect(parsedTool, isNotNull);
      expect(parsedTool!['action'], 'tool_call');
      expect(parsedTool['app'], 'paios');
      expect(parsedTool['tool'], 'get_weather');
      expect((parsedTool['arguments'] as Map)['location'], 'Kyiv');

      final systemResultMsg = toolHistory[2] as Map<String, dynamic>;
      expect(systemResultMsg['user'], 'System');
      expect(
        systemResultMsg['message'],
        '[TOOL RESULT: {"location":"Kyiv","temp_c":14,"condition":"Partly Cloudy","wind_kph":12}]',
      );

      final finalAnswerMsg = toolHistory[3] as Map<String, dynamic>;
      expect(finalAnswerMsg['user'], 'Gemini');
      expect((finalAnswerMsg['thoughtProcess'] as String).isNotEmpty, isTrue);
      expect(finalAnswerMsg['message'], contains('14°C'));
    });
  });

  group('PaiosDemoService.streamLoremIpsumResponse', () {
    test('emits concise structured Lorem Ipsum on turn 0', () async {
      final events = await PaiosDemoService.streamLoremIpsumResponse(
        prompt: 'Explain adaptive spacing',
        enableThinking: false,
        turnIndex: 0,
        minDelayMs: 1,
        maxDelayMs: 2,
      ).toList();

      expect(events.where((e) => e.type == DemoStreamEventType.text), isNotEmpty);
      expect(events.where((e) => e.type == DemoStreamEventType.toolCall), isEmpty);
      expect(events.last.type, DemoStreamEventType.done);
      expect(events.last.text.toLowerCase(), contains('lorem ipsum'));
      expect(events.last.tokenCount, greaterThan(10));
    });

    test('emits long Markdown report with headings, table, list, and code block on turn 1', () async {
      final events = await PaiosDemoService.streamLoremIpsumResponse(
        prompt: 'Write a detailed summary',
        enableThinking: true,
        turnIndex: 1,
        minDelayMs: 1,
        maxDelayMs: 2,
      ).toList();

      expect(events.where((e) => e.type == DemoStreamEventType.thought), isNotEmpty);
      expect(events.last.type, DemoStreamEventType.done);
      final output = events.last.text;
      expect(output, contains('## '));
      expect(output, contains('| :--- |'));
      expect(output, contains('1. '));
      expect(output, contains('```dart'));
    });

    test('emits thought, toolCall, toolResult, text, and done when prompt mentions weather', () async {
      final events = await PaiosDemoService.streamLoremIpsumResponse(
        prompt: 'Check the weather in Kyiv',
        enableThinking: true,
        turnIndex: 0,
        minDelayMs: 1,
        maxDelayMs: 2,
      ).toList();

      final types = events.map((e) => e.type).toList();
      expect(types, contains(DemoStreamEventType.thought));
      expect(types, contains(DemoStreamEventType.toolCall));
      expect(types, contains(DemoStreamEventType.toolResult));
      expect(types, contains(DemoStreamEventType.text));
      expect(types.last, DemoStreamEventType.done);

      final toolCallEvent =
          events.firstWhere((e) => e.type == DemoStreamEventType.toolCall);
      final parsedTool = M3xToolCallParser.extract(toolCallEvent.toolCallJson ?? '');
      expect(parsedTool, isNotNull);
      expect(parsedTool!['tool'], 'get_weather');

      final toolResultEvent =
          events.firstWhere((e) => e.type == DemoStreamEventType.toolResult);
      expect(toolResultEvent.toolResultPayload, startsWith('[TOOL RESULT:'));
    });

    test('stops emitting cleanly when cancelled mid-stream', () async {
      final stream = PaiosDemoService.streamLoremIpsumResponse(
        prompt: 'Generate a long markdown report for cancellation test',
        enableThinking: true,
        turnIndex: 1,
        minDelayMs: 15,
        maxDelayMs: 20,
      );

      final received = <DemoStreamEvent>[];
      final completer = Completer<void>();
      late StreamSubscription<DemoStreamEvent> sub;
      sub = stream.listen(
        (event) async {
          received.add(event);
          if (received.length == 2) {
            await sub.cancel();
            if (!completer.isCompleted) {
              completer.complete();
            }
          }
        },
        onDone: () {
          if (!completer.isCompleted) {
            completer.complete();
          }
        },
      );

      await completer.future.timeout(const Duration(seconds: 2));
      final countAtCancel = received.length;
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(received.length, countAtCancel);
      expect(received.any((e) => e.type == DemoStreamEventType.done), isFalse);
    });
  });

  group('PaiosDemoService.deriveTitleFromPrompt', () {
    test('handles empty and punctuation-only prompts', () {
      expect(PaiosDemoService.deriveTitleFromPrompt(''), 'New Demo Chat');
      expect(PaiosDemoService.deriveTitleFromPrompt('   \n  '), 'New Demo Chat');
      expect(PaiosDemoService.deriveTitleFromPrompt('!!! ???'), 'New Demo Chat');
    });

    test('extracts concise 3-5 word title from short and long prompts', () {
      final shortTitle = PaiosDemoService.deriveTitleFromPrompt(
        'Kyiv weather forecast',
      );
      expect(shortTitle, 'Kyiv Weather Forecast');

      final longTitle = PaiosDemoService.deriveTitleFromPrompt(
        'Please could you tell me about adaptive Material 3 desktop breakpoints and sidebar navigation architecture in Flutter applications?',
      );
      final words = longTitle.split(' ').where((w) => w.isNotEmpty).toList();
      expect(words.length, inInclusiveRange(2, 5));
      expect(longTitle.length, lessThanOrEqualTo(42));
    });

    test('strips markdown fences and list prefixes from multi-line conversations', () {
      final title = PaiosDemoService.deriveTitleFromPrompt(
        '\n - **Adaptive Layout** testing guide\n - Second line message',
      );
      expect(title, contains('Adaptive'));
      expect(title, isNot(contains('*')));
      expect(title, isNot(contains('\n')));
    });
  });

  group('AIEngine.shouldAutoEnableUnsupportedDebugDemo', () {
    test('enables Demo Mode in debug on unsupported Android with no explicit preference', () {
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: true,
          isTestHost: false,
          isAlreadyDemoMode: false,
          hasExplicitDemoPreference: false,
          isAvailable: false,
          hasAnySupportedModel: false,
        ),
        isTrue,
      );
    });

    test('never enables on supported Pixel (hasAnySupportedModel == true) in Debug or Release', () {
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: true,
          isTestHost: false,
          isAlreadyDemoMode: false,
          hasExplicitDemoPreference: false,
          isAvailable: false,
          hasAnySupportedModel: true,
        ),
        isFalse,
      );
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: true,
          isTestHost: false,
          isAlreadyDemoMode: false,
          hasExplicitDemoPreference: false,
          isAvailable: true,
          hasAnySupportedModel: true,
        ),
        isFalse,
      );
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: false,
          isTestHost: false,
          isAlreadyDemoMode: false,
          hasExplicitDemoPreference: false,
          isAvailable: true,
          hasAnySupportedModel: true,
        ),
        isFalse,
      );
    });

    test('never auto-enables on unsupported Android in Release (!kDebugMode)', () {
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: false,
          isTestHost: false,
          isAlreadyDemoMode: false,
          hasExplicitDemoPreference: false,
          isAvailable: false,
          hasAnySupportedModel: false,
        ),
        isFalse,
      );
    });

    test('respects explicit persisted demo_mode_enabled preference from Settings', () {
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: true,
          isTestHost: false,
          isAlreadyDemoMode: false,
          hasExplicitDemoPreference: true,
          isAvailable: false,
          hasAnySupportedModel: false,
        ),
        isFalse,
      );
    });

    test('never auto-enables under flutter test host or when already in Demo Mode', () {
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: true,
          isTestHost: true,
          isAlreadyDemoMode: false,
          hasExplicitDemoPreference: false,
          isAvailable: false,
          hasAnySupportedModel: false,
        ),
        isFalse,
      );
      expect(
        AIEngine.shouldAutoEnableUnsupportedDebugDemo(
          isDebugMode: true,
          isTestHost: false,
          isAlreadyDemoMode: true,
          hasExplicitDemoPreference: false,
          isAvailable: false,
          hasAnySupportedModel: false,
        ),
        isFalse,
      );
    });
  });
}
