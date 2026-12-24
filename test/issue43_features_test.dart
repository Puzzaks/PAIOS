import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/parts/prompt.dart';
import 'package:geminilocal/storage/app_config.dart';
import 'package:geminilocal/storage/chat_repository.dart';
import 'package:hive/hive.dart';
import 'package:m3x_mesh/m3x_mesh.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Issue #43: Blank / Minimal System Prompt', () {
    test(
      'Prompt.generate with empty userprompt and all opt-ins off returns empty string with zero boilerplate',
      () async {
        final promptEngine = Prompt(ghUrl: 'https://github.com/Puzzaks/PAIOS');
        final result = await promptEngine.generate(
          '',
          const [],
          const {},
          addTime: false,
          shareLocale: false,
          tools: const <M3xTool>[],
          includeTools: true,
        );

        expect(result, '');
        expect(result, isNot(contains('## [SYSTEM INSTRUCTIONS]')));
        expect(result, isNot(contains('## [GUIDELINES]')));
      },
    );

    test(
      'Prompt.generate with empty userprompt + addTime injects time without system instructions or guidelines',
      () async {
        final promptEngine = Prompt(ghUrl: 'https://github.com/Puzzaks/PAIOS');
        final result = await promptEngine.generate(
          '   ',
          const [],
          const {},
          addTime: true,
          shareLocale: false,
          tools: const <M3xTool>[],
        );

        expect(result, contains('### [CONTEXTUAL DATA]'));
        expect(result, contains('Current Time:'));
        expect(result, isNot(contains('## [SYSTEM INSTRUCTIONS]')));
        expect(result, isNot(contains('## [GUIDELINES]')));
      },
    );

    test(
      'Prompt.generate with empty userprompt + chat history formats minimal transcript without system instructions or guidelines',
      () async {
        final promptEngine = Prompt(ghUrl: 'https://github.com/Puzzaks/PAIOS');
        final result = await promptEngine.generate(
          '',
          const [
            {'user': 'User', 'time': '1700000000000', 'message': 'Hello'},
            {'user': 'Gemini', 'time': '1700000001000', 'message': 'Hi there!'},
          ],
          const {},
          addTime: false,
          shareLocale: false,
          tools: const <M3xTool>[],
        );

        expect(result, contains('### [CHAT HISTORY]'));
        expect(result, contains('Hello'));
        expect(result, contains('Hi there!'));
        expect(result, isNot(contains('## [SYSTEM INSTRUCTIONS]')));
        expect(result, isNot(contains('## [GUIDELINES]')));
      },
    );
  });

  group('Issue #43: Thinking toggle, AppConfig persistence, Performance stats, Export', () {
    late Directory tempDir;
    const localAiChannel = MethodChannel('flutter_local_ai');

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('paios_issue43_test_');
      Hive.init(tempDir.path);
      await Hive.openBox('paios_storage');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, (call) async => null);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, null);
      if (Hive.isBoxOpen('paios_storage')) {
        await Hive.box('paios_storage').close();
      }
      await Hive.deleteFromDisk();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'AIEngine.effectiveEnableThinking respects setEnableThinking(false) on Nano v4 / thinking-capable models',
      () async {
        final engine = AIEngine();
        addTearDown(engine.dispose);

        engine.modelInfo = {
          'isNanoV4': true,
          'isThinkingModeAvailable': true,
        };

        // Defaults to true out of the box for Nano v4
        expect(engine.enableThinking, isTrue);
        expect(engine.effectiveEnableThinking, isTrue);

        // Turning thinking OFF must actually disable effectiveEnableThinking
        await engine.setEnableThinking(false);
        expect(engine.enableThinking, isFalse);
        expect(engine.effectiveEnableThinking, isFalse);

        // Turning it back ON re-enables it
        await engine.setEnableThinking(true);
        expect(engine.effectiveEnableThinking, isTrue);

        // On non-thinking models, effectiveEnableThinking is always false
        engine.modelInfo = {
          'isNanoV4': false,
          'isThinkingModeAvailable': false,
        };
        expect(engine.effectiveEnableThinking, isFalse);
      },
    );

    test(
      'AppConfig and AIEngine persist showLiveThoughts, showPerformanceStats, and enableThinking in Hive',
      () async {
        final engine = AIEngine();
        addTearDown(engine.dispose);

        expect(engine.config.enableThinking, isTrue);
        expect(engine.showLiveThoughts, isTrue);
        expect(engine.showPerformanceStats, isFalse);

        await engine.setEnableThinking(false);
        await engine.setShowLiveThoughts(false);
        await engine.setShowPerformanceStats(true);

        final box = Hive.box('paios_storage');
        expect(box.get('enableThinking'), isFalse);
        expect(box.get('showLiveThoughts'), isFalse);
        expect(box.get('showPerformanceStats'), isTrue);

        final reloaded = AppConfig(notifyEngine: () {});
        await reloaded.initFromHive();
        expect(reloaded.enableThinking, isFalse);
        expect(reloaded.showLiveThoughts, isFalse);
        expect(reloaded.showPerformanceStats, isTrue);
      },
    );

    test(
      'ChatRepository.addToContext and appendMessage persist performance stats and AIEngine.formatConversationForExport filters internal turns',
      () async {
        final repo = ChatRepository(
          notifyEngine: () {},
          requestTitle: (_) async => 'Perf Chat',
          logEvent: (_, __, ___) async {},
          getDefaultPromptId: () => 'system_default',
        );
        repo.currentChat = 'testing';
        repo.lastPrompt = 'What is the capital of France?';

        await repo.addToContext(
          'Paris is the capital of France.',
          author: 'Gemini Nano v4',
          ttftMs: 145,
          generationTimeMs: 945,
          tokenCount: 32,
          tokPerSec: 40.0,
        );

        expect(repo.context.length, 2);
        final geminiMsg = repo.context[1] as Map;
        expect(geminiMsg['user'], 'Gemini');
        expect(geminiMsg['ttftMs'], 145);
        expect(geminiMsg['generationTimeMs'], 945);
        expect(geminiMsg['tokenCount'], 32);
        expect(geminiMsg['tokPerSec'], 40.0);

        await repo.appendMessage(
          user: 'Gemini',
          message: 'Follow-up answer.',
          ttftMs: 120,
          generationTimeMs: 520,
          tokenCount: 16,
          tokPerSec: 40.0,
        );
        final appended = repo.context.last as Map;
        expect(appended['ttftMs'], 120);
        expect(appended['generationTimeMs'], 520);
        expect(appended['tokenCount'], 16);
        expect(appended['tokPerSec'], 40.0);

        // Verify AIEngine.formatConversationForExport() skips System & raw tool JSON
        final engine = AIEngine();
        addTearDown(engine.dispose);
        engine.context = [
          {'user': 'User', 'time': '1', 'message': 'Check server status'},
          {
            'user': 'Gemini',
            'time': '2',
            'message': '{"tool": "ping_host", "app": "page.puzzak.ptk", "args": {"host": "example.com"}}',
          },
          {
            'user': 'System',
            'time': '3',
            'message': '[TOOL RESULT: {"ok": true, "latencyMs": 12}]',
          },
          {
            'user': 'Gemini',
            'time': '4',
            'message': 'The server is online with 12 ms latency.',
          },
        ];

        final exported = engine.formatConversationForExport();
        expect(
          exported,
          'User:\nCheck server status\n\nPAIOS:\nThe server is online with 12 ms latency.',
        );
        expect(exported, isNot(contains('[TOOL RESULT:')));
        expect(exported, isNot(contains('"tool"')));
      },
    );
  });

  group('Issue #43: Bundled assets (system_blank & Speech Services URL)', () {
    test('prompts_index.json contains system_blank and system_blank.md is empty', () async {
      final indexFile = File('assets/prompts/prompts_index.json');
      expect(await indexFile.exists(), isTrue);
      final decoded = jsonDecode(await indexFile.readAsString()) as List<dynamic>;
      final blankEntry = decoded
          .whereType<Map>()
          .firstWhere((m) => m['id'] == 'system_blank', orElse: () => {});
      expect(blankEntry, isNotEmpty);
      expect(blankEntry['id'], 'system_blank');
      expect(blankEntry['name'].toString(), isNotEmpty);
      expect(blankEntry['description'].toString(), isNotEmpty);

      final blankMd = File('assets/prompts/system_blank.md');
      expect(await blankMd.exists(), isTrue);
      expect((await blankMd.readAsString()).trim(), isEmpty);
    });

    test('mesh_proposals.json includes both Play Store and GitHub release URLs for Speech Services', () async {
      final proposalsFile = File('assets/data/mesh_proposals.json');
      expect(await proposalsFile.exists(), isTrue);
      final decoded = jsonDecode(await proposalsFile.readAsString()) as List<dynamic>;
      final speechEntry = decoded
          .whereType<Map>()
          .firstWhere((m) => m['id'] == 'paios_voice_extension', orElse: () => {});
      expect(speechEntry, isNotEmpty);
      expect(
        speechEntry['url'],
        'https://play.google.com/store/apps/details?id=page.puzzak.speech',
      );
      expect(
        speechEntry['githubUrl'],
        'https://github.com/Puzzaks/speech/releases/latest',
      );
    });
  });
}
