import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/services/demo_ai_service.dart';
import 'package:hive/hive.dart';
import 'package:m3x_mesh/m3x_mesh.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Demo mode test-host default', () {
    test('shouldAutoEnableDemoMode stays false under flutter test unless compile-time defined', () {
      expect(isFlutterTestHost, isTrue);
      expect(shouldAutoEnableDemoMode, kCompileTimeDemoMode);

      final engine = AIEngine();
      addTearDown(engine.dispose);
      expect(engine.isDemoMode, kCompileTimeDemoMode);
    });
  });

  group('trimTrailingIncompleteSentence & isLikelyMidClauseCutoff regressions', () {
    test('does NOT truncate numbered list to bare "2."', () {
      const numberedList =
          'Here are the tools available to you.\n'
          '1. **query_aicore_documentation** - searches docs\n'
          '2. **get_battery_status** - checks battery status';

      expect(AIEngine.isLikelyMidClauseCutoff(numberedList), isFalse);
      expect(
        AIEngine.trimTrailingIncompleteSentence(numberedList),
        numberedList,
      );
    });

    test('never leaves bare "2." when trimming an unmistakable broken tail inside a numbered list', () {
      const brokenListItem =
          'Here are the tools available to you.\n'
          '1. **query_aicore_documentation** - searches docs\n'
          '2. **get_battery_status** - checks the';

      expect(AIEngine.isLikelyMidClauseCutoff(brokenListItem), isTrue);
      final trimmed = AIEngine.trimTrailingIncompleteSentence(brokenListItem);
      expect(trimmed, isNot(endsWith('2.')));
      expect(trimmed, isNot(endsWith('1.')));
      expect(trimmed, 'Here are the tools available to you.');
    });

    test('does NOT delete a readable unpunctuated second phrase', () {
      const readableUnpunctuated =
          'First sentence ends cleanly. Second readable phrase about tools';

      expect(AIEngine.isLikelyMidClauseCutoff(readableUnpunctuated), isFalse);
      expect(
        AIEngine.trimTrailingIncompleteSentence(readableUnpunctuated),
        readableUnpunctuated,
      );
    });

    test('still detects and trims unmistakable mid-clause cutoffs cleanly', () {
      const danglingDeterminer =
          'First sentence ends cleanly. This cuts off because the';
      expect(AIEngine.isLikelyMidClauseCutoff(danglingDeterminer), isTrue);
      expect(
        AIEngine.trimTrailingIncompleteSentence(danglingDeterminer),
        'First sentence ends cleanly.',
      );

      const trailingComma =
          'First sentence ends cleanly. Next we inspect the sensors,';
      expect(AIEngine.isLikelyMidClauseCutoff(trailingComma), isTrue);
      expect(
        AIEngine.trimTrailingIncompleteSentence(trailingComma),
        'First sentence ends cleanly.',
      );

      const trailingApostrophe =
          "First sentence ends cleanly. Right now I can'";
      expect(AIEngine.isLikelyMidClauseCutoff(trailingApostrophe), isTrue);
      expect(
        AIEngine.trimTrailingIncompleteSentence(trailingApostrophe),
        'First sentence ends cleanly.',
      );
    });

    test('detects trailing partial markdown stub and colon header cutoff after LM Studio:', () {
      const bareStub = 'LM Studio:\n*   **';
      expect(AIEngine.isLikelyMidClauseCutoff(bareStub), isTrue);

      const comparisonWithStub =
          'Ollama:\n'
          '*   **Ease of use:** CLI-first local runner with simple pulls.\n\n'
          'LM Studio:\n*   **';
      expect(AIEngine.isLikelyMidClauseCutoff(comparisonWithStub), isTrue);

      const comparisonEndingWithColon =
          'Ollama:\n'
          '*   **Ease of use:** CLI-first local runner with simple pulls.\n\n'
          'LM Studio:';
      expect(
        AIEngine.isLikelyMidClauseCutoff(comparisonEndingWithColon),
        isTrue,
      );
    });

    test('shouldContinueOnDone rescues STOP mid-clause cutoff between soft and hard prose limits', () {
      final engine = AIEngine();
      addTearDown(engine.dispose);

      final longPrefix = List<String>.filled(
        35,
        '*   **Ollama:** Runs local GGUF models with a lightweight CLI.',
      ).join('\n');
      final longComparisonCutoff = '$longPrefix\n\nLM Studio:\n*   **';
      expect(
        longComparisonCutoff.length,
        greaterThan(AIEngine.maxProseSoftStopChars),
      );
      expect(
        longComparisonCutoff.length,
        lessThan(AIEngine.maxProseHardStopChars),
      );
      expect(
        engine.shouldContinueOnDoneForTest('STOP', longComparisonCutoff),
        isTrue,
      );
    });

    test('detects mid-identifier underscore, unclosed inline backtick, and unclosed Markdown link cutoffs without false positives', () {
      expect(
        AIEngine.isLikelyMidClauseCutoff('Material 3 eXtended: The `m3x_'),
        isTrue,
      );
      expect(
        AIEngine.isLikelyMidClauseCutoff('Download: [https://lmstudio.ai/"'),
        isTrue,
      );
      expect(
        AIEngine.isLikelyMidClauseCutoff('Check [LM Studio](https://lmstudio.ai'),
        isTrue,
      );
      expect(
        AIEngine.isLikelyMidClauseCutoff('The `m3x_ui` package is modular.'),
        isFalse,
      );
      expect(
        AIEngine.isLikelyMidClauseCutoff(
          'Download: [LM Studio](https://lmstudio.ai).',
        ),
        isFalse,
      );
    });
  });

  group('Stutter/repeat detector & continuation stitching regressions', () {
    test('list items sharing a 24+ char prefix do NOT false-trigger stutter/repeat loop trimming', () {
      const listWithSharedPrefix =
          '1. PAIOS provides tools for weather.\n'
          '2. PAIOS provides tools for battery.';

      final stutter = AIEngine.detectAndTrimStutterLoop(listWithSharedPrefix);
      expect(stutter.detected, isFalse);
      expect(stutter.text, listWithSharedPrefix);

      expect(
        AIEngine.stitchContinuation(
          '1. PAIOS provides tools for weather.\n',
          '2. PAIOS provides tools for battery.',
        ),
        listWithSharedPrefix,
      );

      expect(
        AIEngine.stitchContinuation(
          '1. PAIOS provides tools for weather.\n2. ',
          'PAIOS provides tools for battery.',
        ),
        listWithSharedPrefix,
      );

      const bulletList =
          '- PAIOS provides tools for weather.\n'
          '- PAIOS provides tools for battery.';
      expect(
        AIEngine.stitchContinuation(
          '- PAIOS provides tools for weather.\n',
          '- PAIOS provides tools for battery.',
        ),
        bulletList,
      );
    });

    test('still catches verbatim repeated long list item body (>= 36 chars, >= 6 words)', () {
      const duplicateListItem =
          '1. PAIOS provides on-device tools for checking weather and battery.\n'
          '2. PAIOS provides on-device tools for checking weather and battery.';

      final stutter = AIEngine.detectAndTrimStutterLoop(duplicateListItem);
      expect(stutter.detected, isTrue);
      expect(
        stutter.text,
        '1. PAIOS provides on-device tools for checking weather and battery.',
      );
    });

    test('strips stray leading PAIOS: and Assistant: speaker prefixes from continuation chunks', () {
      expect(
        AIEngine.stitchContinuation(
          'First sentence ends cleanly.',
          'PAIOS: Second sentence continues smoothly.',
        ),
        'First sentence ends cleanly. Second sentence continues smoothly.',
      );
      expect(
        AIEngine.stitchContinuation(
          'First sentence ends cleanly.',
          '... Assistant: Second sentence continues smoothly.',
        ),
        'First sentence ends cleanly. Second sentence continues smoothly.',
      );
    });

    test('stripLeadingSpeakerPrefix strips echoed Assistant/PAIOS/Gemini prefixes and leaves normal text untouched', () {
      expect(
        AIEngine.stripLeadingSpeakerPrefix('Assistant: Hello there!'),
        'Hello there!',
      );
      expect(
        AIEngine.stripLeadingSpeakerPrefix('  assistant :   Hello there!'),
        'Hello there!',
      );
      expect(
        AIEngine.stripLeadingSpeakerPrefix('PAIOS: Here is your answer.'),
        'Here is your answer.',
      );
      expect(
        AIEngine.stripLeadingSpeakerPrefix('Gemini: Sure thing.'),
        'Sure thing.',
      );
      expect(
        AIEngine.stripLeadingSpeakerPrefix('Assistants are helpful in daily workflows.'),
        'Assistants are helpful in daily workflows.',
      );
      expect(
        AIEngine.stripLeadingSpeakerPrefix('Here are the tools available:'),
        'Here are the tools available:',
      );
    });

    test('detectAndTrimStutterLoop catches repeated bulleted tool-list loop with paios_ prefix, escaped underscores, double-bold glitch, and trailing stub', () {
      const loopedToolList =
          'Here are the tools available:\n'
          '*   **get_battery_status:** Checks the device battery level.\n'
          '*   **query_aicore_documentation:** Queries AI Core documentation.\n'
          '*   **alerts_get:** Fetches current air raid alerts.\n'
          '*   **demo_ping:** Pings the demo extension.\n'
          '*   **ptk_status:** Checks PTK status.\n'
          '*   **paios_get_battery_status:** Checks the device battery level.\n'
          '*   **paios **paios\\_query\\_aicore\\_documentation:** Queries AI Core documentation.\n'
          '*   **alerts_get:** Fetches current air raid alerts.\n'
          '*   **';

      final result = AIEngine.detectAndTrimStutterLoop(loopedToolList);
      expect(result.detected, isTrue);
      expect(
        result.text,
        'Here are the tools available:\n'
        '*   **get_battery_status:** Checks the device battery level.\n'
        '*   **query_aicore_documentation:** Queries AI Core documentation.\n'
        '*   **alerts_get:** Fetches current air raid alerts.\n'
        '*   **demo_ping:** Pings the demo extension.\n'
        '*   **ptk_status:** Checks PTK status.',
      );
    });

    test('detectAndTrimStutterLoop does NOT false-trigger on distinct tool lists or Pros/Cons sections', () {
      const uniqueTools =
          'Here are the tools available:\n'
          '*   **get_battery_status:** Checks battery.\n'
          '*   **query_aicore_documentation:** Queries docs.\n'
          '*   **alerts_get:** Fetches alerts.';
      final uniqueResult = AIEngine.detectAndTrimStutterLoop(uniqueTools);
      expect(uniqueResult.detected, isFalse);
      expect(uniqueResult.text, uniqueTools);

      const prosCons =
          'Option A:\n'
          '- **Pros:** Fast and lightweight.\n'
          '- **Cons:** Limited feature set.\n\n'
          'Option B:\n'
          '- **Pros:** Full-featured.\n'
          '- **Cons:** Uses more memory.';
      final prosConsResult = AIEngine.detectAndTrimStutterLoop(prosCons);
      expect(prosConsResult.detected, isFalse);
      expect(prosConsResult.text, prosCons);
    });

    test('detectAndTrimStutterLoop preserves multi-section comparisons with identical bold and snake_case field labels', () {
      const comparison =
          'Ollama\n'
          '- **Tagline:** Run open-source LLMs locally from the command line.\n'
          '- **Categories:** Local LLM Runner, CLI Tool.\n'
          '- **Use Cases:** Local chat, coding assistants, and local API serving.\n'
          '- **Platforms:** macOS, Linux, and Windows.\n'
          '- **Price:** Free and open source.\n'
          '- **License:** MIT License.\n'
          '- **Hardware:** Runs on CPU, Apple Silicon, NVIDIA, and AMD GPUs.\n'
          '- **Download:** https://ollama.com/download\n'
          '- **Article:** https://promptquorum.com/apps/ollama\n'
          '- **max_context:** Up to 128k tokens depending on model quantization.\n\n'
          'LM Studio\n'
          '- **Tagline:** Desktop application for discovering and running local LLMs.\n'
          '- **Categories:** Local LLM Runner, Desktop GUI.\n'
          '- **Use Cases:** Interactive chat, model benchmarking, and local server.\n'
          '- **Platforms:** macOS, Windows, and Linux desktop builds.\n'
          '- **Price:** Free for personal and workplace use.\n'
          '- **License:** Proprietary freeware.\n'
          '- **Hardware:** Supports Apple Silicon, CUDA, Vulkan, and CPU inference.\n'
          '- **Download:** https://lmstudio.ai/download\n'
          '- **Article:** https://promptquorum.com/apps/lm-studio\n'
          '- **max_context:** Configurable per model up to the full context window.';

      final result = AIEngine.detectAndTrimStutterLoop(comparison);
      expect(result.detected, isFalse);
      expect(result.text, comparison);
    });

    test('detectAndTrimStutterLoop still catches cross-section verbatim full-line restarts', () {
      const restartedEntity =
          'Ollama\n'
          '- **Tagline:** Run open-source LLMs locally from the command line.\n'
          '- **Use Cases:** Local chat, coding assistants, and local API serving.\n'
          '- **Hardware:** Runs on CPU, Apple Silicon, NVIDIA, and AMD GPUs.\n\n'
          'Ollama\n'
          '- **Tagline:** Run open-source LLMs locally from the command line.\n'
          '- **Use Cases:** Local chat, coding assistants, and local API serving.\n'
          '- **Hardware:** Runs on CPU, Apple Silicon, NVIDIA, and AMD GPUs.';

      final result = AIEngine.detectAndTrimStutterLoop(restartedEntity);
      expect(result.detected, isTrue);
      expect(
        result.text,
        'Ollama\n'
        '- **Tagline:** Run open-source LLMs locally from the command line.\n'
        '- **Use Cases:** Local chat, coding assistants, and local API serving.\n'
        '- **Hardware:** Runs on CPU, Apple Silicon, NVIDIA, and AMD GPUs.\n\n'
        'Ollama',
      );
    });

    test('detectAndTrimStutterLoop does not suffer catastrophic backtracking (ReDoS) on Markdown tables and horizontal rules', () {
      const markdownWithTableAndRule =
          'Here is a comparison of local LLM runners:\n\n'
          '| Tool | Platform | License | Notes |\n'
          '|----------------------------------|----------|---------|-------|\n'
          '| Ollama | macOS, Linux, Windows | MIT | CLI-first local runner |\n'
          '| LM Studio | macOS, Linux, Windows | Freeware | Desktop GUI |\n\n'
          '----------------------------------------\n\n'
          'Both tools support running GGUF models locally.';

      final sw = Stopwatch()..start();
      final result = AIEngine.detectAndTrimStutterLoop(markdownWithTableAndRule);
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(200));
      expect(result.detected, isFalse);
      expect(result.text, markdownWithTableAndRule);
    });

    test('scrubTrailingPartialMarkdown strips trailing incomplete bullet/bold stubs and preserves valid markdown', () {
      expect(
        AIEngine.scrubTrailingPartialMarkdown(
          '*   **get_battery_status:** Checks battery.\n*   **',
        ),
        '*   **get_battery_status:** Checks battery.',
      );
      expect(
        AIEngine.scrubTrailingPartialMarkdown(
          '- **get_battery_status:** Checks battery.\n- **',
        ),
        '- **get_battery_status:** Checks battery.',
      );
      expect(
        AIEngine.scrubTrailingPartialMarkdown(
          '*   **get_battery_status:** Checks battery.\n*   **paios_',
        ),
        '*   **get_battery_status:** Checks battery.',
      );
      expect(
        AIEngine.scrubTrailingPartialMarkdown(
          '*   **get_battery_status:** Checks battery.\n\n- ',
        ),
        '*   **get_battery_status:** Checks battery.',
      );

      const validShortBoldItem = 'Items:\n- **Apple**\n- **Banana**';
      expect(
        AIEngine.scrubTrailingPartialMarkdown(validShortBoldItem),
        validShortBoldItem,
      );

      const closedCodeBlock = 'Example:\n```dart\nfinal x = 1;\n```';
      expect(
        AIEngine.scrubTrailingPartialMarkdown(closedCodeBlock),
        closedCodeBlock,
      );
    });
  });

  group('Continuation toolsSummary, budgets & Nano v4 cutoff rescue', () {
    late Directory tempDir;
    const localAiChannel = MethodChannel('flutter_local_ai');
    const eventsChannel = EventChannel('flutter_local_ai_events');
    final List<String> capturedInitInstructions = <String>[];

    setUp(() async {
      capturedInitInstructions.clear();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('paios_cutoff_reg_');
      Hive.init(tempDir.path);
      await Hive.openBox('paios_storage');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, (call) async {
        if (call.method == 'initAiCore' || call.method == 'init') {
          final args = call.arguments;
          if (args is Map && args['instructions'] is String) {
            capturedInitInstructions.add(args['instructions'] as String);
          }
          return {
            'status': 'available',
            'available': true,
            'statusCode': 3,
            'version': 'nano-v4',
            'isNanoV4': true,
          };
        }
        if (call.method == 'getModelInfo') {
          return {
            'status': 'available',
            'available': true,
            'statusCode': 3,
            'version': 'nano-v4',
            'isNanoV4': true,
          };
        }
        return null;
      });
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(eventsChannel, null);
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

    test('Nano v4 rescues STOP mid-clause cutoff and continuation init carries toolsSummary', () async {
      int round = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        eventsChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            final r = round++;
            scheduleMicrotask(() {
              if (r == 0) {
                const first =
                    'Here are the apps with tools available:\n1. PAIOS with';
                events.success({
                  'status': 'Streaming',
                  'response': {'text': first, 'reason': 'STOP'},
                });
                events.success({
                  'status': 'Done',
                  'reason': 'STOP',
                  'response': {'text': first, 'reason': 'STOP'},
                });
              } else {
                const second =
                    'PAIOS: weather_forecast and get_alerts from Alerts.';
                events.success({
                  'status': 'Streaming',
                  'response': {'text': second, 'reason': 'STOP'},
                });
                events.success({
                  'status': 'Done',
                  'reason': 'STOP',
                  'response': {'text': second, 'reason': 'STOP'},
                });
              }
            });
          },
        ),
      );

      final engine = AIEngine();
      addTearDown(engine.dispose);
      engine.chats['test_chat'] = <String, dynamic>{
        'name': 'Existing Test Chat',
        'history': '[]',
      };
      engine.currentChat = 'test_chat';
      engine.isAvailable = true;
      engine.isInitialized = true;
      engine.modelInfo = {'version': 'nano-v4', 'isNanoV4': true};
      await engine.setExtensionEnabled('paios.weather', true);
      engine.toolRegistry.register(
        const M3xTool(
          name: 'weather_forecast',
          app: 'paios',
          description: 'Weather forecast',
          parameters: {'type': 'object', 'properties': {}},
        ),
      );
      engine.toolRegistry.register(
        const M3xTool(
          name: 'get_alerts',
          app: 'page.puzzak.alerts',
          description: 'Air raid alerts',
          parameters: {'type': 'object', 'properties': {}},
        ),
      );
      engine.prompt.text = 'List all apps and tools you have available';

      await engine.generateStream();
      for (int i = 0;
          i < 80 &&
              (engine.isLoading ||
                  engine.isGenerating ||
                  engine.isContinuing ||
                  engine.context.length < 2);
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(round, 2);
      expect(capturedInitInstructions.length, greaterThanOrEqualTo(2));
      final continuationInstruction = capturedInitInstructions.last;
      expect(continuationInstruction, contains('## [CONTINUATION]'));
      expect(continuationInstruction, contains('### [AVAILABLE APPS & TOOLS]'));
      expect(continuationInstruction, contains('weather_forecast'));
      expect(continuationInstruction, contains('page.puzzak.alerts'));
      expect(continuationInstruction, contains('get_alerts'));

      expect(
        engine.context.last['message'],
        'Here are the apps with tools available:\n1. PAIOS with weather_forecast and get_alerts from Alerts.',
      );
    });

    test('runOpenAiPassthroughTurn strips echoed Assistant: prefix monotonically and scrubs trailing partial markdown', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        eventsChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            scheduleMicrotask(() {
              for (final partial in const <String>[
                'Ass',
                'Assistant:',
                'Assistant: ',
                'Assistant: Hello',
                'Assistant: Hello world.\n*   **',
              ]) {
                events.success({
                  'status': 'Streaming',
                  'response': {'text': partial, 'reason': 'STOP'},
                });
              }
              events.success({
                'status': 'Done',
                'reason': 'STOP',
                'response': {
                  'text': 'Assistant: Hello world.\n*   **',
                  'reason': 'STOP',
                  'tokenCount': 8,
                },
              });
            });
          },
        ),
      );

      final engine = AIEngine();
      addTearDown(engine.dispose);
      final emitted = <String>[];
      final result = await engine.runOpenAiPassthroughTurn(
        systemPrompt: 'You are helpful.',
        prompt: 'User: Hi\nAssistant:',
        onText: emitted.add,
      );

      expect(result.error, isEmpty);
      expect(result.text, 'Hello world.');
      expect(emitted, isNotEmpty);
      for (final chunk in emitted) {
        expect(chunk.startsWith('Ass'), isFalse);
        expect(chunk.startsWith('Assistant'), isFalse);
      }
      expect(emitted.first, 'Hello');
    });
  });

  group('Nano v4 1.9.1 stability regressions', () {
    late Directory tempDir;
    const localAiChannel = MethodChannel('flutter_local_ai');
    const eventsChannel = EventChannel('flutter_local_ai_events');

    bool? readEnableThinking(Object? arguments) {
      if (arguments is Map) {
        final payload = arguments['payload'];
        if (payload is Map) {
          final config = payload['config'];
          if (config is Map && config['enableThinking'] is bool) {
            return config['enableThinking'] as bool;
          }
        }
      }
      return null;
    }

    bool isTitleGenerationCall(Object? arguments) {
      if (arguments is Map) {
        final payload = arguments['payload'];
        if (payload is Map) {
          final prompt = payload['prompt'];
          if (prompt is String &&
              (prompt.contains('Create a short, 3-5 word title') ||
                  prompt.contains('Generate a short'))) {
            return true;
          }
        }
      }
      return false;
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('paios_nano_v4_191_');
      Hive.init(tempDir.path);
      await Hive.openBox('paios_storage');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, (call) async {
        if (call.method == 'initAiCore' ||
            call.method == 'init' ||
            call.method == 'getModelInfo') {
          return {
            'status': 'available',
            'available': true,
            'statusCode': 3,
            'version': 'gemini-nano-v4-fast',
            'isNanoV4': true,
            'isThinkingModeAvailable': true,
          };
        }
        return null;
      });
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(eventsChannel, null);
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

    test('Thought-only empty turn retries with enableThinking: false', () async {
      int round = 0;
      final capturedEnableThinking = <bool?>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        eventsChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            if (isTitleGenerationCall(arguments)) {
              scheduleMicrotask(() {
                events.success({
                  'status': 'Done',
                  'reason': 'STOP',
                  'response': {'text': 'Test Title', 'reason': 'STOP'},
                });
              });
              return;
            }
            final r = round++;
            capturedEnableThinking.add(readEnableThinking(arguments));
            scheduleMicrotask(() {
              if (r == 0) {
                events.success({
                  'status': 'Streaming',
                  'thought': 'thinking...',
                  'response': {'text': '', 'thought': 'thinking...'},
                });
                events.success({
                  'status': 'Done',
                  'reason': 'MAX_TOKENS',
                  'thought': 'thinking...',
                  'response': {'text': '', 'reason': 'MAX_TOKENS'},
                });
              } else {
                events.success({
                  'status': 'Streaming',
                  'response': {'text': 'Hello there!', 'reason': 'STOP'},
                });
                events.success({
                  'status': 'Done',
                  'reason': 'STOP',
                  'response': {'text': 'Hello there!', 'reason': 'STOP'},
                });
              }
            });
          },
        ),
      );

      final engine = AIEngine();
      addTearDown(engine.dispose);
      engine.chats['test_chat'] = <String, dynamic>{
        'name': 'Existing Test Chat',
        'history': '[]',
      };
      engine.currentChat = 'test_chat';
      engine.isAvailable = true;
      engine.isInitialized = true;
      engine.modelInfo = {
        'version': 'gemini-nano-v4-fast',
        'isNanoV4': true,
        'isThinkingModeAvailable': true,
      };
      engine.prompt.text = 'hello';

      await engine.generateStream();
      for (int i = 0;
          i < 160 &&
              (engine.isLoading ||
                  engine.isGenerating ||
                  engine.isContinuing ||
                  engine.context.length < 2);
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(round, 2);
      expect(capturedEnableThinking, [true, false]);
      expect(engine.isError, isFalse);
      expect(engine.context.last['message'], 'Hello there!');
    });

    test('Tool synthesis ErrorCode 5 COMPUTE_ERROR retries with enableThinking: false and succeeds', () async {
      int round = 0;
      final capturedEnableThinking = <bool?>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        eventsChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            if (isTitleGenerationCall(arguments)) {
              scheduleMicrotask(() {
                events.success({
                  'status': 'Done',
                  'reason': 'STOP',
                  'response': {'text': 'Test Title', 'reason': 'STOP'},
                });
              });
              return;
            }
            final r = round++;
            capturedEnableThinking.add(readEnableThinking(arguments));
            scheduleMicrotask(() {
              if (r == 0) {
                const toolCallJson =
                    '{"tool": "get_battery_status", "app": "paios", "args": {}}';
                events.success({
                  'status': 'Streaming',
                  'response': {'text': toolCallJson, 'reason': 'STOP'},
                });
                events.success({
                  'status': 'Done',
                  'reason': 'STOP',
                  'response': {'text': toolCallJson, 'reason': 'STOP'},
                });
              } else if (r == 1) {
                events.success({
                  'status': 'Error',
                  'error':
                      '[ErrorCode 5] AICore failed with error type 2-INFERENCE_ERROR and error code 5-COMPUTE_ERROR: Inference failed.',
                });
              } else {
                const answer = 'Your battery is at 84% and charging.';
                events.success({
                  'status': 'Streaming',
                  'response': {'text': answer, 'reason': 'STOP'},
                });
                events.success({
                  'status': 'Done',
                  'reason': 'STOP',
                  'response': {'text': answer, 'reason': 'STOP'},
                });
              }
            });
          },
        ),
      );

      final engine = AIEngine();
      addTearDown(engine.dispose);
      engine.chats['test_chat'] = <String, dynamic>{
        'name': 'Existing Test Chat',
        'history': '[]',
      };
      engine.currentChat = 'test_chat';
      engine.isAvailable = true;
      engine.isInitialized = true;
      engine.modelInfo = {
        'version': 'gemini-nano-v4-fast',
        'isNanoV4': true,
        'isThinkingModeAvailable': true,
      };
      await engine.setExtensionEnabled('paios.device', true);
      engine.toolRegistry.register(
        M3xTool(
          name: 'get_battery_status',
          app: 'paios',
          description: 'Checks device battery status',
          parameters: const {'type': 'object', 'properties': {}},
          handler: (_) async => {
            'level': 84,
            'battery_level': '84%',
            'charging': true,
            'is_charging': true,
            'status': 'Charging',
          },
        ),
      );
      engine.prompt.text = 'what battery level';

      await engine.generateStream();
      for (int i = 0;
          i < 200 &&
              (engine.isLoading ||
                  engine.isGenerating ||
                  engine.isContinuing ||
                  !engine.context.any(
                    (m) =>
                        m['user'] == 'Gemini' &&
                        (m['message']?.toString().contains('84%') ?? false),
                  ));
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(round, 3);
      expect(capturedEnableThinking.length, 3);
      expect(capturedEnableThinking[1], isFalse);
      expect(capturedEnableThinking[2], isFalse);
      expect(engine.isError, isFalse);
      expect(
        engine.context.last['message'],
        'Your battery is at 84% and charging.',
      );
    });

    test('Terminal AICore error completes runLocalServerTurn immediately (no 3-minute hang)', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
        eventsChannel,
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            scheduleMicrotask(() {
              events.success({
                'status': 'Error',
                'error':
                    '[ErrorCode 5] AICore failed with error type 2-INFERENCE_ERROR and error code 5-COMPUTE_ERROR: Inference failed.',
              });
            });
          },
        ),
      );

      final engine = AIEngine();
      addTearDown(engine.dispose);
      engine.chats['test_chat'] = <String, dynamic>{
        'name': 'Existing Test Chat',
        'history': '[]',
      };
      engine.currentChat = 'test_chat';
      engine.isAvailable = true;
      engine.isInitialized = true;
      engine.modelInfo = {
        'version': 'gemini-nano-v4-fast',
        'isNanoV4': true,
        'isThinkingModeAvailable': true,
      };

      final stopwatch = Stopwatch()..start();
      final trace = await engine
          .runLocalServerTurn(
            userPrompt: 'hello',
            sessionId: 'eval_terminal_error_test',
            chatKey: '0',
          )
          .timeout(const Duration(seconds: 5));
      stopwatch.stop();

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
      expect(trace.error, isNotNull);
      expect(trace.error, isNotEmpty);
    });
  });

  group('MCP request merging (buildEffectiveMcpRequest)', () {
    test('preserves user entities when model passes generic sub-request', () {
      final merged = AIEngine.buildEffectiveMcpRequest(
        argRequest: 'search repositories',
        userPrompt: "Can you read Puzzak's github repos?",
      );
      expect(merged, contains('Puzzak'));
      expect(
        merged,
        "Can you read Puzzak's github repos? (sub-request: search repositories)",
      );
    });

    test('returns userPrompt when argRequest is empty or already contained', () {
      expect(
        AIEngine.buildEffectiveMcpRequest(
          argRequest: '',
          userPrompt: "Can you read Puzzak's github repos?",
        ),
        "Can you read Puzzak's github repos?",
      );
      expect(
        AIEngine.buildEffectiveMcpRequest(
          argRequest: "puzzak's github repos",
          userPrompt: "Can you read Puzzak's github repos?",
        ),
        "Can you read Puzzak's github repos?",
      );
    });

    test('returns argRequest when userPrompt is empty or already contained', () {
      expect(
        AIEngine.buildEffectiveMcpRequest(
          argRequest: 'search repositories for Puzzak',
          userPrompt: '',
        ),
        'search repositories for Puzzak',
      );
      expect(
        AIEngine.buildEffectiveMcpRequest(
          argRequest: "Can you read Puzzak's github repos? Focus on PAIOS.",
          userPrompt: "Can you read Puzzak's github repos?",
        ),
        "Can you read Puzzak's github repos? Focus on PAIOS.",
      );
    });
  });
}
