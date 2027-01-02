import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Compile-time switch to enable Dummy / Lorem Ipsum Demo Mode on any platform:
/// `flutter run --dart-define=PAIOS_DEMO_MODE=true`
const bool kCompileTimeDemoMode =
    bool.fromEnvironment('PAIOS_DEMO_MODE', defaultValue: false);

/// Compile-time switch to force showing `IntroPage` on desktop demo startup:
/// `flutter run -d windows --dart-define=PAIOS_DEMO_SHOW_INTRO=true`
const bool kDemoShowIntro =
    bool.fromEnvironment('PAIOS_DEMO_SHOW_INTRO', defaultValue: false);

/// Returns `true` when running on a native desktop operating system
/// (Windows, macOS, or Linux).
bool get isDesktopPlatform =>
    !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

/// Returns `true` when executing inside a `flutter test` runner process.
bool get isFlutterTestHost =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

/// Returns `true` when Demo Mode should auto-enable by default.
///
/// Auto-enables on compile-time `PAIOS_DEMO_MODE=true` or real desktop apps,
/// while staying off by default under `flutter test` so Android MethodChannel
/// mock tests exercise the real AICore codepath unless `setDemoMode(true)` is
/// explicitly invoked.
bool get shouldAutoEnableDemoMode =>
    kCompileTimeDemoMode || (isDesktopPlatform && !isFlutterTestHost);

/// Event kinds emitted by [PaiosDemoService.streamLoremIpsumResponse].
enum DemoStreamEventType {
  thought,
  toolCall,
  toolResult,
  text,
  done,
}

/// A single streaming event emitted by [PaiosDemoService].
class DemoStreamEvent {
  final DemoStreamEventType type;
  final String text;
  final String? thought;
  final String? toolCallJson;
  final String? toolResultPayload;
  final int tokenCount;
  final int elapsedMs;

  const DemoStreamEvent({
    required this.type,
    this.text = '',
    this.thought,
    this.toolCallJson,
    this.toolResultPayload,
    this.tokenCount = 0,
    this.elapsedMs = 0,
  });
}

/// Offline Dummy / Lorem Ipsum AI simulator for Windows desktop testing and
/// unsupported Android devices without Google AICore.
class PaiosDemoService {
  PaiosDemoService._();

  static const String demoAssistantAuthor = 'Gemini Nano v4';

  static final RegExp _toolTriggerRegex = RegExp(
    r'\b(tool|weather|forecast|search|docs|documentation|list|kyiv|battery|mesh)\b',
    caseSensitive: false,
  );

  static final RegExp _longReportTriggerRegex = RegExp(
    r'\b(report|table|markdown|long|code|stress|benchmark|layout|spec)\b',
    caseSensitive: false,
  );

  /// Builds realistic Nano v4 capability metadata for Demo Mode.
  static Map<String, dynamic> buildMockModelInfo({
    required String releaseStage,
    required String preference,
  }) {
    final normalizedStage =
        releaseStage.trim().toLowerCase() == 'preview' ? 'preview' : 'stable';
    final normalizedPref =
        preference.trim().toLowerCase() == 'fast' ? 'fast' : 'full';

    String hostOsLabel() {
      if (kIsWeb) return 'Web Browser';
      try {
        return '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
      } catch (_) {
        return 'Desktop Sandbox';
      }
    }

    String hostDeviceLabel() {
      if (kIsWeb) return 'PAIOS Web Demo';
      if (Platform.isWindows) return 'Windows Desktop (PAIOS Demo)';
      if (Platform.isMacOS) return 'macOS Desktop (PAIOS Demo)';
      if (Platform.isLinux) return 'Linux Desktop (PAIOS Demo)';
      if (Platform.isAndroid) return 'Android (Demo Sim Mode)';
      return 'PAIOS Demo Host';
    }

    final variants = <Map<String, dynamic>>[
      {
        'releaseStage': 'stable',
        'preference': 'full',
        'statusCode': 3,
        'status': 'available',
        'available': true,
        'baseModelName': 'gemini-nano-demo-v4-full',
        'isActive': normalizedStage == 'stable' && normalizedPref == 'full',
      },
      {
        'releaseStage': 'stable',
        'preference': 'fast',
        'statusCode': 3,
        'status': 'available',
        'available': true,
        'baseModelName': 'gemini-nano-demo-v4-fast',
        'isActive': normalizedStage == 'stable' && normalizedPref == 'fast',
      },
      {
        'releaseStage': 'preview',
        'preference': 'full',
        'statusCode': 3,
        'status': 'available',
        'available': true,
        'baseModelName': 'gemini-nano-demo-v4-preview-full',
        'isActive': normalizedStage == 'preview' && normalizedPref == 'full',
      },
      {
        'releaseStage': 'preview',
        'preference': 'fast',
        'statusCode': 3,
        'status': 'available',
        'available': true,
        'baseModelName': 'gemini-nano-demo-v4-preview-fast',
        'isActive': normalizedStage == 'preview' && normalizedPref == 'fast',
      },
    ];

    return <String, dynamic>{
      'version': 'Demo Sim (Nano v4)',
      'aicoreVersion': 'demo-sim-4.0.0',
      'aicoreInstalled': true,
      'isBeta': normalizedStage == 'preview',
      'baseModelName': 'gemini-nano-demo-v4',
      'releaseStage': normalizedStage,
      'preference': normalizedPref,
      'isNanoV4': true,
      'isThinkingModeAvailable': true,
      'isSystemPromptAvailable': true,
      'isCachingAvailable': true,
      'fellBackToStable': false,
      'stableFastAvailable': true,
      'previewAvailable': true,
      'previewFastAvailable': true,
      'previewFullAvailable': true,
      'fastAvailable': true,
      'status': 'available',
      'statusCode': 3,
      'available': true,
      'hasAnySupportedModel': true,
      'hasAnyAvailableModel': true,
      'isDemoMode': true,
      'deviceModel': hostDeviceLabel(),
      'osVersion': hostOsLabel(),
      'modelVariants': variants,
    };
  }

  /// Returns 4 pre-populated demo conversations matching the exact
  /// `ChatRepository` + `elements.dart` schema:
  /// 1. Pinned short Q&A explaining PAIOS Demo Mode & adaptive breakpoints.
  /// 2. Long multi-turn Markdown stress-test chat (6+ turns).
  /// 3. Thought-Process + Tool-Call + System tool result + synthesized answer.
  /// 4. Archived chat so the Archived badge and `ArchivedChatsPage` are active.
  static Map<String, dynamic> buildDemoSeedChats({DateTime? now}) {
    final baseTime = now ?? DateTime.now();

    String ts(Duration offset) =>
        baseTime.subtract(offset).millisecondsSinceEpoch.toString();

    int countTokens(List<Map<String, dynamic>> messages) {
      int total = 0;
      for (final msg in messages) {
        final text = msg['message']?.toString().trim() ?? '';
        if (text.isNotEmpty) {
          total += text.split(RegExp(r'\s+')).length;
        }
      }
      return total;
    }

    Map<String, dynamic> makeChat({
      required String name,
      required bool pinned,
      required bool isArchived,
      required List<Map<String, dynamic>> messages,
      required Duration createdOffset,
      required Duration updatedOffset,
    }) {
      return <String, dynamic>{
        'name': name,
        'tokens': countTokens(messages).toString(),
        'messageCount': messages.length,
        'pinned': pinned,
        'isArchived': isArchived,
        'promptId': 'system_default',
        'history': jsonEncode(messages),
        'created': ts(createdOffset),
        'updated': ts(updatedOffset),
      };
    }

    // 1. Pinned short Q&A introducing PAIOS Demo Mode & live resize breakpoints.
    final pinnedMessages = <Map<String, dynamic>>[
      {
        'user': 'User',
        'time': ts(const Duration(minutes: 14)),
        'message':
            'Welcome! How do I test PAIOS adaptive layouts in Demo Mode?',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(minutes: 13, seconds: 50)),
        'message':
            '### Welcome to PAIOS Adaptive Demo Mode\n\n'
                'PAIOS is running with **Demo Sim (Nano v4)** so you can explore the full Material 3 interface, live streaming, thinking traces, and agentic tool bubbles without requiring Android AICore hardware.\n\n'
                '**Drag the window edges to test every adaptive breakpoint live:**\n'
                '- **Phone (`< 680dp`)**: Single-pane mobile navigation with stacked chat list and full-screen conversation view.\n'
                '- **Foldable (`680–960dp`)**: Balanced dual-pane adaptive shell with compact sidebar and responsive message width.\n'
                '- **Tablet / Desktop (`>= 960dp`)**: Expanded master-detail workspace with spacious reading measure and persistent sidebar.\n\n'
                'Try sending any prompt below—mention **weather**, **search**, or **docs** to trigger simulated thinking and tool calls!',
      },
      {
        'user': 'User',
        'time': ts(const Duration(minutes: 12)),
        'message': 'Can I reset these sample conversations later?',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(minutes: 11, seconds: 48)),
        'message':
            'Yes! Open **Settings → Demo Mode** at any time to toggle Demo Mode on or off, or tap **Reset Demo Chats** to restore all four showcase conversations immediately.',
      },
    ];

    // 2. Long multi-turn Markdown stress-test chat (6+ turns / 8 messages).
    final markdownMessages = <Map<String, dynamic>>[
      {
        'user': 'User',
        'time': ts(const Duration(hours: 3, minutes: 45)),
        'message':
            'Generate a comprehensive Markdown stress-test document with headings, lists, and Lorem Ipsum prose.',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(hours: 3, minutes: 44)),
        'message':
            '## Architecture Overview — Lorem Ipsum Modular Design\n\n'
                'Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.\n\n'
                '### Core Principles\n'
                '- **Zero physical pixel coupling**: Always rely on `LayoutBuilder` constraints and `Expanded`/`Flexible` rows.\n'
                '- **Adaptive typography**: Keep line lengths comfortable across compact, medium, and expanded windows.\n'
                '- **Smooth 60/120fps scrolling**: Avoid heavy synchronous work on the UI thread during token streaming.\n\n'
                '> *"Duis aute irure dolor in reprehenderit in voluptate velit esse cillum dolore eu fugiat nulla pariatur."*',
      },
      {
        'user': 'User',
        'time': ts(const Duration(hours: 3, minutes: 40)),
        'message':
            'Add a comparison table for layout breakpoints and performance targets.',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(hours: 3, minutes: 39)),
        'message':
            '## Adaptive Breakpoint Comparison Matrix\n\n'
                '| Window Class | Width Range | Navigation Pattern | Target Pane Split | Frame Budget |\n'
                '| :--- | :--- | :--- | :--- | :--- |\n'
                '| Compact (Phone) | `< 680dp` | Push / Pop stack | 100% single pane | `<= 8.3ms` |\n'
                '| Medium (Foldable) | `680–960dp` | Adaptive split rail | 38% / 62% | `<= 8.3ms` |\n'
                '| Expanded (Desktop) | `>= 960dp` | Persistent sidebar | 320dp + flex detail | `<= 8.3ms` |\n\n'
                'Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia deserunt mollit anim id est laborum. Curabitur pretium tincidunt lacus, nulla gravida orci a odio.',
      },
      {
        'user': 'User',
        'time': ts(const Duration(hours: 3, minutes: 35)),
        'message':
            'Show a Dart widget snippet and a JSON configuration payload to stress-test fenced code blocks.',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(hours: 3, minutes: 34)),
        'message':
            '## Fenced Code Block Verification\n\n'
                '```dart\n'
                'class AdaptiveWorkspace extends StatelessWidget {\n'
                '  const AdaptiveWorkspace({super.key, required this.sidebar, required this.detail});\n\n'
                '  final Widget sidebar;\n'
                '  final Widget detail;\n\n'
                '  @override\n'
                '  Widget build(BuildContext context) {\n'
                '    return LayoutBuilder(\n'
                '      builder: (context, constraints) {\n'
                '        if (constraints.maxWidth < 680) return detail;\n'
                '        final double railWidth = constraints.maxWidth >= 960 ? 340 : 280;\n'
                '        return Row(\n'
                '          children: [\n'
                '            SizedBox(width: railWidth, child: sidebar),\n'
                '            const VerticalDivider(width: 1),\n'
                '            Expanded(child: detail),\n'
                '          ],\n'
                '        );\n'
                '      },\n'
                '    );\n'
                '  }\n'
                '}\n'
                '```\n\n'
                '```json\n'
                '{\n'
                '  "model": "gemini-nano-demo-v4",\n'
                '  "streamingCadenceMs": [25, 45],\n'
                '  "breakpoints": { "compact": 680, "expanded": 960 },\n'
                '  "enableThinking": true\n'
                '}\n'
                '```',
      },
      {
        'user': 'User',
        'time': ts(const Duration(hours: 3, minutes: 30)),
        'message':
            'Finish with a numbered checklist and two long Lorem Ipsum paragraphs for scroll testing.',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(hours: 3, minutes: 29)),
        'message':
            '## Verification Checklist\n\n'
                '1. Resize the window smoothly from `1280dp` down to `380dp` and confirm zero overflow banners.\n'
                '2. Toggle system Light and Dark themes to validate Material 3 surface containers.\n'
                '3. Inspect long code blocks, tables, and blockquotes for crisp horizontal wrapping.\n'
                '4. Verify scroll position persistence when switching between chats in the sidebar.\n\n'
                '### Extended Prose Stress Block\n\n'
                'Pellentesque habitant morbi tristique senectus et netus et malesuada fames ac turpis egestas. Vestibulum tortor quam, feugiat vitae, ultricies eget, tempor sit amet, ante. Donec eu libero sit amet quam egestas semper. Aenean ultricies mi vitae est. Mauris placerat eleifend leo. Quisque sit amet est et sapien ullamcorper pharetra. Vestibulum erat wisi, condimentum sed, commodo vitae, ornare sit amet, wisi.\n\n'
                'Praesent dapibus, neque id cursus faucibus, tortor neque egestas augue, eu vulputate magna eros eu erat. Aliquam erat volutpat. Nam dui mi, tincidunt quis, accumsan porttitor, facilisis luctus, metus. Phasellus ultrices nulla quis nibh. Quisque a lectus. Donec consectetuer ligula vulputate sem tristique cursus.',
      },
    ];

    // 3. Thought-Process + Tool-Call + System tool result + synthesized final answer.
    final toolCallMessages = <Map<String, dynamic>>[
      {
        'user': 'User',
        'time': ts(const Duration(hours: 1, minutes: 10)),
        'message':
            'What is the current weather forecast in Kyiv, and should I bring a jacket?',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(hours: 1, minutes: 9, seconds: 52)),
        'thoughtProcess':
            'The user is asking for live weather conditions in Kyiv and a clothing recommendation.\n'
                '1. I should not guess current temperatures.\n'
                '2. The `get_weather` tool on `paios` accepts a `location` argument.\n'
                '3. Invoke `get_weather` with `{"location": "Kyiv"}` and then synthesize a concise recommendation from the returned metrics.',
        'message':
            '{"action":"tool_call","app":"paios","tool":"get_weather","description":"Checking local weather forecast","arguments":{"location":"Kyiv"}}',
      },
      {
        'user': 'System',
        'time': ts(const Duration(hours: 1, minutes: 9, seconds: 50)),
        'message':
            '[TOOL RESULT: {"location":"Kyiv","temp_c":14,"condition":"Partly Cloudy","wind_kph":12}]',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(hours: 1, minutes: 9, seconds: 45)),
        'thoughtProcess':
            'Received structured weather telemetry for Kyiv: 14°C, Partly Cloudy, wind 12 km/h. '
                'This is mild and slightly breezy, so a light jacket or layered sweater is ideal.',
        'message':
            '### Kyiv Weather Summary\n\n'
                '- **Temperature**: `14°C`\n'
                '- **Conditions**: Partly Cloudy\n'
                '- **Wind**: `12 km/h`\n\n'
                'Yes—**a light jacket or windbreaker** is a good idea, especially in shaded areas or if you plan to be outdoors into the evening.',
      },
    ];

    // 4. Archived chat so the Archived badge and ArchivedChatsPage are populated immediately.
    final archivedMessages = <Map<String, dynamic>>[
      {
        'user': 'User',
        'time': ts(const Duration(days: 2, hours: 4)),
        'message': 'Quick assistant note: summarize my offline sprint goals.',
      },
      {
        'user': 'Gemini',
        'author': demoAssistantAuthor,
        'time': ts(const Duration(days: 2, hours: 3, minutes: 59)),
        'message':
            'Here is your archived sprint summary:\n\n'
                '- Finalize adaptive layout breakpoints (`< 680dp`, `680–960dp`, `>= 960dp`).\n'
                '- Verify cross-platform toast/snackbar notifications on Windows desktop.\n'
                '- Keep all on-device voice and AICore hooks intact for Android devices.\n\n'
                'Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.',
      },
    ];

    final pinnedId = ts(const Duration(minutes: 15));
    final markdownId = ts(const Duration(hours: 4));
    final toolId = ts(const Duration(hours: 1, minutes: 12));
    final archivedId = ts(const Duration(days: 2, hours: 5));

    return <String, dynamic>{
      pinnedId: makeChat(
        name: 'PAIOS Adaptive Demo Guide',
        pinned: true,
        isArchived: false,
        messages: pinnedMessages,
        createdOffset: const Duration(minutes: 15),
        updatedOffset: const Duration(minutes: 11),
      ),
      toolId: makeChat(
        name: 'Kyiv Weather & Tool Trace',
        pinned: false,
        isArchived: false,
        messages: toolCallMessages,
        createdOffset: const Duration(hours: 1, minutes: 12),
        updatedOffset: const Duration(hours: 1, minutes: 9),
      ),
      markdownId: makeChat(
        name: 'Markdown & Layout Stress Test',
        pinned: false,
        isArchived: false,
        messages: markdownMessages,
        createdOffset: const Duration(hours: 4),
        updatedOffset: const Duration(hours: 3, minutes: 29),
      ),
      archivedId: makeChat(
        name: 'Archived Assistant Sprint Note',
        pinned: false,
        isArchived: true,
        messages: archivedMessages,
        createdOffset: const Duration(days: 2, hours: 5),
        updatedOffset: const Duration(days: 2, hours: 3),
      ),
    };
  }

  /// Streams simulated Lorem Ipsum responses with realistic variable-length
  /// chunks (25–45ms cadence by default, configurable for fast unit tests).
  ///
  /// Supports 3 rotating / keyword-triggered archetypes:
  /// 1. Concise structured Lorem Ipsum (~50–80 words).
  /// 2. Long rich Markdown Lorem Ipsum report (~220–320 words with headings,
  ///    table, numbered list, and fenced code block).
  /// 3. Simulated Thinking + Tool Call + Synthesized Lorem Ipsum answer (when
  ///    [enableThinking] is true on the thinking turn or when [prompt] mentions
  ///    `tool`, `weather`, `search`, `docs`, or `list`).
  ///
  /// Cancelling the returned stream subscription halts emission immediately.
  static Stream<DemoStreamEvent> streamLoremIpsumResponse({
    required String prompt,
    required bool enableThinking,
    required int turnIndex,
    int minDelayMs = 25,
    int maxDelayMs = 45,
  }) {
    final controller = StreamController<DemoStreamEvent>();
    bool cancelled = false;
    final stopwatch = Stopwatch();

    controller.onCancel = () {
      cancelled = true;
    };

    controller.onListen = () {
      unawaited(() async {
        stopwatch.start();
        final trimmedPrompt = prompt.trim();
        final bool keywordTool = _toolTriggerRegex.hasMatch(trimmedPrompt);
        final bool keywordLong = _longReportTriggerRegex.hasMatch(trimmedPrompt);

        final int normalizedTurn = turnIndex < 0 ? 0 : turnIndex;
        final int archetype;
        if (keywordTool) {
          archetype = 2;
        } else if (keywordLong) {
          archetype = 1;
        } else if (enableThinking && normalizedTurn % 3 == 2) {
          archetype = 2;
        } else {
          archetype = normalizedTurn % 3;
        }

        Future<bool> pauseStep(int stepIndex) async {
          if (cancelled || controller.isClosed) return false;
          final low = minDelayMs < 0 ? 0 : minDelayMs;
          final high = maxDelayMs < low ? low : maxDelayMs;
          final span = high - low + 1;
          final delayMs = low + ((stepIndex * 7 + trimmedPrompt.length) % span);
          if (delayMs > 0) {
            await Future<void>.delayed(Duration(milliseconds: delayMs));
          }
          return !cancelled && !controller.isClosed;
        }

        int totalTokens = 0;

        Future<bool> streamThought(String fullThought) async {
          final pieces = _chunkText(fullThought, minChars: 14, maxChars: 28);
          final buffer = StringBuffer();
          for (int i = 0; i < pieces.length; i++) {
            if (!await pauseStep(i)) return false;
            buffer.write(pieces[i]);
            totalTokens += _estimateChunkTokens(pieces[i]);
            controller.add(
              DemoStreamEvent(
                type: DemoStreamEventType.thought,
                thought: buffer.toString(),
                tokenCount: totalTokens,
                elapsedMs: stopwatch.elapsedMilliseconds,
              ),
            );
          }
          return !cancelled && !controller.isClosed;
        }

        Future<String?> streamText(String fullText, {String? thought}) async {
          final pieces = _chunkText(fullText, minChars: 8, maxChars: 22);
          final buffer = StringBuffer();
          for (int i = 0; i < pieces.length; i++) {
            if (!await pauseStep(i + 3)) return null;
            buffer.write(pieces[i]);
            totalTokens += _estimateChunkTokens(pieces[i]);
            controller.add(
              DemoStreamEvent(
                type: DemoStreamEventType.text,
                text: buffer.toString(),
                thought: thought,
                tokenCount: totalTokens,
                elapsedMs: stopwatch.elapsedMilliseconds,
              ),
            );
          }
          return buffer.toString();
        }

        try {
          if (archetype == 2) {
            final toolSpec = _selectSimulatedTool(trimmedPrompt);
            final thoughtText =
                'Analyzing request: "${_previewPrompt(trimmedPrompt)}".\n'
                '1. Intent matches local demo tool `${toolSpec.toolName}`.\n'
                '2. Preparing structured JSON tool invocation with validated arguments.\n'
                '3. Will synthesize a concise Markdown response once tool telemetry returns.';

            if (enableThinking || keywordTool) {
              if (!await streamThought(thoughtText)) return;
            }

            if (!await pauseStep(11)) return;
            final toolCallJson = jsonEncode(<String, dynamic>{
              'action': 'tool_call',
              'app': 'paios',
              'tool': toolSpec.toolName,
              'description': toolSpec.description,
              'arguments': toolSpec.arguments,
            });
            totalTokens += _estimateChunkTokens(toolCallJson);
            controller.add(
              DemoStreamEvent(
                type: DemoStreamEventType.toolCall,
                text: toolCallJson,
                thought: (enableThinking || keywordTool) ? thoughtText : null,
                toolCallJson: toolCallJson,
                tokenCount: totalTokens,
                elapsedMs: stopwatch.elapsedMilliseconds,
              ),
            );

            // Simulate brief tool execution latency
            if (!await pauseStep(17)) return;
            if (!await pauseStep(23)) return;

            final toolResultStr = '[TOOL RESULT: ${jsonEncode(toolSpec.result)}]';
            controller.add(
              DemoStreamEvent(
                type: DemoStreamEventType.toolResult,
                toolResultPayload: toolResultStr,
                tokenCount: totalTokens,
                elapsedMs: stopwatch.elapsedMilliseconds,
              ),
            );

            final synthThought =
                'Tool `${toolSpec.toolName}` returned structured data. '
                'Formatting key metrics into a clean summary with Lorem Ipsum synthesis.';
            if (enableThinking) {
              if (!await streamThought(synthThought)) return;
            }

            final synthText = toolSpec.synthesizedAnswer;
            final finalText = await streamText(
              synthText,
              thought: enableThinking ? synthThought : null,
            );
            if (finalText == null || cancelled || controller.isClosed) return;

            controller.add(
              DemoStreamEvent(
                type: DemoStreamEventType.done,
                text: finalText,
                thought: enableThinking ? synthThought : null,
                tokenCount: totalTokens,
                elapsedMs: stopwatch.elapsedMilliseconds,
              ),
            );
          } else if (archetype == 1) {
            final thoughtText = enableThinking
                ? 'Planning a structured long-form Markdown report for "${_previewPrompt(trimmedPrompt)}" '
                    'covering architecture highlights, a comparison table, numbered verification steps, and a Dart code example.'
                : null;
            if (thoughtText != null) {
              if (!await streamThought(thoughtText)) return;
            }

            final longReport = _buildLongMarkdownReport(trimmedPrompt);
            final finalText = await streamText(longReport, thought: thoughtText);
            if (finalText == null || cancelled || controller.isClosed) return;

            controller.add(
              DemoStreamEvent(
                type: DemoStreamEventType.done,
                text: finalText,
                thought: thoughtText,
                tokenCount: totalTokens,
                elapsedMs: stopwatch.elapsedMilliseconds,
              ),
            );
          } else {
            final thoughtText = enableThinking
                ? 'Summarizing key points concisely for "${_previewPrompt(trimmedPrompt)}" in a compact structured layout.'
                : null;
            if (thoughtText != null) {
              if (!await streamThought(thoughtText)) return;
            }

            final concise = _buildConciseLoremResponse(trimmedPrompt);
            final finalText = await streamText(concise, thought: thoughtText);
            if (finalText == null || cancelled || controller.isClosed) return;

            controller.add(
              DemoStreamEvent(
                type: DemoStreamEventType.done,
                text: finalText,
                thought: thoughtText,
                tokenCount: totalTokens,
                elapsedMs: stopwatch.elapsedMilliseconds,
              ),
            );
          }
        } finally {
          stopwatch.stop();
          if (!controller.isClosed) {
            await controller.close();
          }
        }
      }());
    };

    return controller.stream;
  }

  /// Derives a clean, concise 3–5 word title locally from [prompt].
  static String deriveTitleFromPrompt(String prompt) {
    final cleaned = prompt
        .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
        .replaceAll(RegExp(r'[#*_`~>\[\](){}"' r"']"), ' ')
        .replaceAll(RegExp(r'^[\s\-•]+', multiLine: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (cleaned.isEmpty) {
      return 'New Demo Chat';
    }

    // Take the first non-empty line/segment before punctuation if multi-line.
    final firstLine = prompt
        .split('\n')
        .map((line) => line.replaceFirst(RegExp(r'^\s*[-•*]\s*'), '').trim())
        .firstWhere((line) => line.isNotEmpty, orElse: () => cleaned);

    final sanitized = firstLine
        .replaceAll(RegExp(r'[*#_`~>\[\](){}"' r"']"), ' ')
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s\-]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    if (sanitized.isEmpty) {
      return 'New Demo Chat';
    }

    final words = sanitized
        .split(' ')
        .where((w) => w.isNotEmpty)
        .toList(growable: false);
    if (words.isEmpty) {
      return 'New Demo Chat';
    }

    const fillerWords = <String>{
      'please',
      'can',
      'could',
      'would',
      'you',
      'me',
      'tell',
      'about',
      'the',
      'a',
      'an',
      'for',
      'of',
      'to',
      'in',
      'on',
      'is',
      'are',
      'what',
      'how',
      'do',
      'i',
    };

    final meaningful = words
        .where((w) => !fillerWords.contains(w.toLowerCase()))
        .toList(growable: false);

    final chosen = (meaningful.length >= 3 ? meaningful : words).take(4).toList();
    final title = chosen
        .map((w) => w.length <= 1
            ? w.toUpperCase()
            : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');

    if (title.length > 42) {
      return '${title.substring(0, 39).trimRight()}...';
    }
    return title;
  }

  static String _previewPrompt(String prompt) {
    if (prompt.isEmpty) return 'demo prompt';
    final singleLine = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= 64) return singleLine;
    return '${singleLine.substring(0, 61)}...';
  }

  /// Splits `input` into variable-length word-aligned slices for realistic streaming cadence.
  static List<String> _chunkText(
    String input, {
    required int minChars,
    required int maxChars,
  }) {
    if (input.isEmpty) return const <String>[];
    final chunks = <String>[];
    int offset = 0;
    int step = 0;
    final span = (maxChars - minChars).clamp(1, 100);
    while (offset < input.length) {
      final targetLen = minChars + ((step * 5 + 3) % span);
      int end = (offset + targetLen).clamp(offset + 1, input.length);
      if (end < input.length) {
        final nextSpace = input.indexOf(' ', end);
        if (nextSpace != -1 && nextSpace - end <= 5) {
          end = nextSpace + 1;
        }
      }
      chunks.add(input.substring(offset, end));
      offset = end;
      step++;
    }
    return chunks;
  }

  static int _estimateChunkTokens(String chunk) {
    final trimmed = chunk.trim();
    if (trimmed.isEmpty) return 0;
    final words = trimmed.split(RegExp(r'\s+')).length;
    return words > 0 ? words : 1;
  }

  static String _buildConciseLoremResponse(String prompt) {
    final topic = deriveTitleFromPrompt(prompt);
    return '**$topic — Demo Summary**\n\n'
        'Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. '
        'Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.\n\n'
        '- **Clarity**: Duis aute irure dolor in reprehenderit in voluptate velit esse cillum.\n'
        '- **Responsiveness**: Excepteur sint occaecat cupidatat non proident, sunt in culpa qui officia.\n'
        '- **Status**: Streaming completed smoothly in PAIOS Demo Mode.';
  }

  static String _buildLongMarkdownReport(String prompt) {
    final topic = deriveTitleFromPrompt(prompt);
    return '## $topic — Detailed Demo Report\n\n'
        'Lorem ipsum dolor sit amet, consectetur adipiscing elit. Vivamus lacinia odio vitae vestibulum vestibulum. '
        'Cras venenatis euismod malesuada. Nullam ac erat ante. Integer vel justo eget magna fermentum iaculis eu non diam.\n\n'
        '### Key Observations\n'
        '1. **Adaptive Container Width**: Curabitur non nulla sit amet nisl tempus convallis quis ac lectus. Donec sollicitudin molestie malesuada.\n'
        '2. **Streaming Stability**: Pellentesque in ipsum id orci porta dapibus. Proin eget tortor risus. Mauris blandit aliquet elit.\n'
        '3. **Typography & Contrast**: Vestibulum ante ipsum primis in faucibus orci luctus et ultrices posuere cubilia curae; Donec velit neque.\n\n'
        '### Benchmark Comparison\n\n'
        '| Stage | Viewport Width | Cadence | Token Budget | Status |\n'
        '| :--- | :--- | :--- | :--- | :--- |\n'
        '| Phone | `< 680dp` | `30ms` | `256` | Pass |\n'
        '| Foldable | `680–960dp` | `35ms` | `512` | Pass |\n'
        '| Desktop | `>= 960dp` | `40ms` | `1024` | Pass |\n\n'
        '### Reference Snippet\n\n'
        '```dart\n'
        'final metrics = <String, Object>{\n'
        '  \'mode\': \'demo-sim-nano-v4\',\n'
        '  \'topic\': \'$topic\',\n'
        '  \'adaptive\': true,\n'
        '};\n'
        'debugPrint(metrics.toString());\n'
        '```\n\n'
        '> *"Sed ut perspiciatis unde omnis iste natus error sit voluptatem accusantium doloremque laudantium, totam rem aperiam."*\n\n'
        'Nemo enim ipsam voluptatem quia voluptas sit aspernatur aut odit aut fugit, sed quia consequuntur magni dolores eos qui ratione voluptatem sequi nesciunt. '
        'Neque porro quisquam est, qui dolorem ipsum quia dolor sit amet, consectetur, adipisci velit.';
  }

  /// Selects a deterministic mock tool scenario (docs, workspace search, or weather) from `prompt`.
  static _DemoToolScenario _selectSimulatedTool(String prompt) {
    final lower = prompt.toLowerCase();
    if (lower.contains('doc') || lower.contains('aicore')) {
      return const _DemoToolScenario(
        toolName: 'query_aicore_documentation',
        description: 'Searching local documentation',
        arguments: <String, dynamic>{'query': 'Gemini Nano adaptive context'},
        result: <String, dynamic>{
          'section': 'Prompt API & Context Budget',
          'max_tokens': 4096,
          'recommended_turn': 1024,
          'status': 'ok',
        },
        synthesizedAnswer:
            '### Documentation Lookup Result\n\n'
            'The bundled documentation reports a **4,096 token** total context window with a recommended **1,024–2,048 token** turn budget.\n\n'
            'Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed do eiusmod tempor incididunt ut labore et dolore magna aliqua, ensuring reliable on-device responsiveness.',
      );
    }
    if (lower.contains('search') || lower.contains('list')) {
      return const _DemoToolScenario(
        toolName: 'demo_workspace_search',
        description: 'Searching demo workspace records',
        arguments: <String, dynamic>{'query': 'adaptive layout checkpoints'},
        result: <String, dynamic>{
          'matches': 3,
          'items': [
            'Phone (< 680dp)',
            'Foldable (680-960dp)',
            'Tablet/Desktop (>= 960dp)',
          ],
        },
        synthesizedAnswer:
            '### Workspace Search Summary\n\n'
            'Found **3 matching checkpoints** in the demo catalog:\n'
            '1. **Phone (`< 680dp`)** — compact single-pane flow.\n'
            '2. **Foldable (`680–960dp`)** — balanced two-pane layout.\n'
            '3. **Tablet / Desktop (`>= 960dp`)** — full master-detail workspace.\n\n'
            'Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.',
      );
    }
    return const _DemoToolScenario(
      toolName: 'get_weather',
      description: 'Checking local weather forecast',
      arguments: <String, dynamic>{'location': 'Kyiv'},
      result: <String, dynamic>{
        'location': 'Kyiv',
        'temp_c': 14,
        'condition': 'Partly Cloudy',
        'wind_kph': 12,
      },
      synthesizedAnswer:
          '### Local Weather Forecast — Kyiv\n\n'
          '- **Temperature**: `14°C`\n'
          '- **Sky**: Partly Cloudy\n'
          '- **Wind**: `12 km/h`\n\n'
          'Lorem ipsum dolor sit amet, consectetur adipiscing elit. Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.',
    );
  }
}

/// Mock tool invocation and synthesized response bundle used in Demo Mode.
class _DemoToolScenario {
  final String toolName;
  final String description;
  final Map<String, dynamic> arguments;
  final Map<String, dynamic> result;
  final String synthesizedAnswer;

  const _DemoToolScenario({
    required this.toolName,
    required this.description,
    required this.arguments,
    required this.result,
    required this.synthesizedAnswer,
  });
}
