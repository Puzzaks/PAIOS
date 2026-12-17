import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/services/local_ai_server.dart';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<({int statusCode, String rawText, HttpHeaders headers})> _httpGetRaw(
  Uri uri, {
  Map<String, String>? headers,
}) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    headers?.forEach((k, v) => req.headers.set(k, v));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    return (
      statusCode: res.statusCode,
      rawText: body,
      headers: res.headers,
    );
  } finally {
    client.close(force: true);
  }
}

Future<({int statusCode, Map<String, dynamic> json, HttpHeaders headers})>
    _httpGetJson(Uri uri) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    final decoded =
        body.trim().isEmpty ? <String, dynamic>{} : jsonDecode(body);
    return (
      statusCode: res.statusCode,
      json: decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{},
      headers: res.headers,
    );
  } finally {
    client.close(force: true);
  }
}

Future<({int statusCode, Map<String, dynamic> json, HttpHeaders headers})>
    _httpPostJson(Uri uri, Map<String, dynamic> payload) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri);
    req.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    req.write(jsonEncode(payload));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    final decoded =
        body.trim().isEmpty ? <String, dynamic>{} : jsonDecode(body);
    return (
      statusCode: res.statusCode,
      json: decoded is Map
          ? Map<String, dynamic>.from(decoded)
          : <String, dynamic>{},
      headers: res.headers,
    );
  } finally {
    client.close(force: true);
  }
}

Future<({int statusCode, String rawText, HttpHeaders headers})> _httpPostRaw(
  Uri uri,
  Map<String, dynamic> payload,
) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri);
    req.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    req.write(jsonEncode(payload));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    return (
      statusCode: res.statusCode,
      rawText: body,
      headers: res.headers,
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  group('PaiosLocalAiServer & AIEngine Local Server Integration', () {
    late Directory tempDir;
    late AIEngine engine;
    const localAiChannel = MethodChannel('flutter_local_ai');

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('paios_local_server_test_');
      Hive.init(tempDir.path);
      await Hive.openBox('paios_storage');
      await Hive.openBox('settings');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, (call) async => null);

      engine = AIEngine();
      await engine.setDemoMode(true, seedIfEmpty: false);
      // Bind an ephemeral loopback port (0) and start server
      await engine.setLocalServerPort(0);
      await engine.setLocalServerEnabled(true);
    });

    tearDown(() async {
      await engine.setLocalServerEnabled(false);
      engine.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(localAiChannel, null);
      if (Hive.isBoxOpen('settings')) {
        await Hive.box('settings').close();
      }
      if (Hive.isBoxOpen('paios_storage')) {
        await Hive.box('paios_storage').close();
      }
      await Hive.deleteFromDisk();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('GET /paios/v1/status & GET /v1/models return valid JSON, CORS headers, and model list', () async {
      expect(engine.localServerEnabled, isTrue);
      expect(engine.localServerRunning, isTrue);
      final port = engine.localServerPort;
      expect(port, greaterThan(0));
      expect(engine.localServerUrls, contains('http://127.0.0.1:$port/v1'));

      final statusRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/status'),
      );
      expect(statusRes.statusCode, HttpStatus.ok);
      expect(
        statusRes.headers.value('access-control-allow-origin'),
        '*',
      );
      expect(statusRes.json['ok'], isTrue);
      expect(statusRes.json['running'], isTrue);
      expect(statusRes.json['port'], port);
      expect(statusRes.json['isDemoMode'], isTrue);
      expect(statusRes.json['isAvailable'], isTrue);
      expect(statusRes.json['isInitialized'], isTrue);
      expect(statusRes.json['modelInfo'], isA<Map>());
      expect(statusRes.json['activeTools'], isA<List>());

      final modelsRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/v1/models'),
      );
      expect(modelsRes.statusCode, HttpStatus.ok);
      expect(modelsRes.json['object'], 'list');
      final data = modelsRes.json['data'] as List<dynamic>;
      final ids = data.map((m) => (m as Map)['id']?.toString()).toList();
      expect(ids, contains('paios-local'));
      expect(ids, contains('paios-demo-sim'));
    });

    test('POST /v1/chat/completions (stream: false and stream: true SSE) returns complete Lorem Ipsum reply + paios_trace', () async {
      final port = engine.localServerPort;
      final endpoint = Uri.parse('http://127.0.0.1:$port/v1/chat/completions');

      // 1. Non-streaming (stream: false)
      final syncRes = await _httpPostJson(endpoint, <String, dynamic>{
        'model': 'paios-local',
        'stream': false,
        'messages': <Map<String, String>>[
          <String, String>{
            'role': 'user',
            'content': 'Summarize adaptive layout clarity in PAIOS.',
          },
        ],
      });
      expect(syncRes.statusCode, HttpStatus.ok);
      expect(syncRes.json['object'], 'chat.completion');
      final choices = syncRes.json['choices'] as List<dynamic>;
      expect(choices, isNotEmpty);
      final message = (choices.first as Map)['message'] as Map;
      final content = message['content']?.toString() ?? '';
      expect(content.toLowerCase(), contains('lorem ipsum'));

      final trace = syncRes.json['paios_trace'] as Map<String, dynamic>;
      expect(trace['committed_text'], content);
      expect(trace['raw_chunks'], isA<List>());
      expect((trace['raw_chunks'] as List).isNotEmpty, isTrue);
      expect(trace['deleted_tail_chars'], 0);
      expect(trace['deleted_tail_text'], '');

      // 2. Streaming SSE (stream: true)
      final sseRes = await _httpPostRaw(endpoint, <String, dynamic>{
        'model': 'paios-local',
        'stream': true,
        'messages': <Map<String, String>>[
          <String, String>{
            'role': 'user',
            'content': 'Generate a quick demo summary.',
          },
        ],
      });
      expect(sseRes.statusCode, HttpStatus.ok);
      expect(
        sseRes.headers.contentType?.mimeType,
        'text/event-stream',
      );
      expect(sseRes.rawText, contains('data: [DONE]'));

      final accumulated = StringBuffer();
      Map<String, dynamic>? finalTrace;
      for (final line in sseRes.rawText.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        final payload = trimmed.substring(5).trim();
        if (payload == '[DONE]' || payload.isEmpty) continue;
        final parsed = jsonDecode(payload) as Map<String, dynamic>;
        final cList = parsed['choices'] as List<dynamic>?;
        if (cList != null && cList.isNotEmpty) {
          final delta = (cList.first as Map)['delta'] as Map?;
          final chunkText = delta?['content']?.toString() ?? '';
          accumulated.write(chunkText);
        }
        if (parsed['paios_trace'] is Map) {
          finalTrace = Map<String, dynamic>.from(parsed['paios_trace'] as Map);
        }
      }
      expect(accumulated.toString().toLowerCase(), contains('lorem ipsum'));
      expect(finalTrace, isNotNull);
      expect(finalTrace!['committed_text'], accumulated.toString());
    });

    test('POST /v1/completions supports non-streaming, SSE streaming, stop sequences, and rejects missing/empty prompt', () async {
      final port = engine.localServerPort;
      final endpoint = Uri.parse('http://127.0.0.1:$port/v1/completions');

      // 1. Missing or empty prompt -> 400 invalid_request_error
      final missingPromptRes = await _httpPostJson(endpoint, <String, dynamic>{
        'model': 'paios-local',
      });
      expect(missingPromptRes.statusCode, HttpStatus.badRequest);
      expect(
        (missingPromptRes.json['error'] as Map?)?['type'],
        'invalid_request_error',
      );

      final emptyPromptRes = await _httpPostJson(endpoint, <String, dynamic>{
        'model': 'paios-local',
        'prompt': '   ',
      });
      expect(emptyPromptRes.statusCode, HttpStatus.badRequest);
      expect(
        (emptyPromptRes.json['error'] as Map?)?['type'],
        'invalid_request_error',
      );

      // 2. Non-streaming (stream: false) with list prompt
      final syncRes = await _httpPostJson(endpoint, <String, dynamic>{
        'model': 'paios-local',
        'stream': false,
        'prompt': <String>['Complete this line:', 'PAIOS local server test.'],
      });
      expect(syncRes.statusCode, HttpStatus.ok);
      expect(syncRes.json['id']?.toString(), startsWith('cmpl-paios-'));
      expect(syncRes.json['object'], 'text_completion');
      expect(syncRes.json['model'], 'paios-local');
      expect(syncRes.json['created'], isA<int>());
      final choices = syncRes.json['choices'] as List<dynamic>;
      expect(choices, hasLength(1));
      final firstChoice = choices.first as Map<String, dynamic>;
      final completionText = firstChoice['text']?.toString() ?? '';
      expect(completionText.toLowerCase(), contains('lorem ipsum'));
      expect(firstChoice['index'], 0);
      expect(firstChoice['logprobs'], isNull);
      expect(firstChoice['finish_reason'], 'stop');
      final usage = syncRes.json['usage'] as Map<String, dynamic>;
      expect(usage['prompt_tokens'], greaterThan(0));
      expect(usage['completion_tokens'], greaterThan(0));
      expect(
        usage['total_tokens'],
        (usage['prompt_tokens'] as int) + (usage['completion_tokens'] as int),
      );

      // 3. Non-streaming with stop sequence truncation
      final stopRes = await _httpPostJson(endpoint, <String, dynamic>{
        'model': 'paios-local',
        'stream': false,
        'prompt': 'Generate demo text.',
        'stop': 'ipsum',
      });
      expect(stopRes.statusCode, HttpStatus.ok);
      final stoppedText =
          ((stopRes.json['choices'] as List).first as Map)['text']?.toString() ??
              '';
      expect(stoppedText.toLowerCase(), contains('lorem'));
      expect(stoppedText.toLowerCase(), isNot(contains('ipsum')));

      // 4. Streaming SSE (stream: true)
      final sseRes = await _httpPostRaw(endpoint, <String, dynamic>{
        'model': 'paios-local',
        'stream': true,
        'prompt': 'Stream a legacy text completion.',
      });
      expect(sseRes.statusCode, HttpStatus.ok);
      expect(
        sseRes.headers.contentType?.mimeType,
        'text/event-stream',
      );
      expect(sseRes.rawText, contains('data: [DONE]'));

      final accumulated = StringBuffer();
      String? lastFinishReason;
      String? lastText;
      int chunkCount = 0;
      for (final line in sseRes.rawText.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        final payload = trimmed.substring(5).trim();
        if (payload == '[DONE]' || payload.isEmpty) continue;
        final parsed = jsonDecode(payload) as Map<String, dynamic>;
        expect(parsed['object'], 'text_completion');
        expect(parsed['id']?.toString(), startsWith('cmpl-paios-'));
        final cList = parsed['choices'] as List<dynamic>;
        expect(cList, hasLength(1));
        final choice = cList.first as Map<String, dynamic>;
        expect(choice['index'], 0);
        expect(choice['logprobs'], isNull);
        final chunkText = choice['text']?.toString() ?? '';
        accumulated.write(chunkText);
        lastText = chunkText;
        lastFinishReason = choice['finish_reason']?.toString();
        chunkCount++;
      }
      expect(chunkCount, greaterThan(1));
      expect(accumulated.toString().toLowerCase(), contains('lorem ipsum'));
      expect(lastText, '');
      expect(lastFinishReason, 'stop');
    });

    test('POST /paios/v1/eval captures raw_chunks, committed_text, deleted_tail_text, tool_calls, and multi-turn session_id history persistence', () async {
      final port = engine.localServerPort;
      final evalUri = Uri.parse('http://127.0.0.1:$port/paios/v1/eval');

      // 1. Weather/tool prompt triggers tool_calls in trace
      final toolEval = await _httpPostJson(evalUri, <String, dynamic>{
        'prompt': 'Check the weather forecast in Kyiv using a tool.',
        'session_id': 'qa_tool_session',
        'reset_session': true,
        'stream_events': false,
      });
      expect(toolEval.statusCode, HttpStatus.ok);
      expect(toolEval.json['session_id'], 'qa_tool_session');
      expect(toolEval.json['is_demo_mode'], isTrue);
      expect(toolEval.json['raw_chunks'], isA<List>());
      expect((toolEval.json['raw_chunks'] as List).isNotEmpty, isTrue);
      expect(
        toolEval.json['committed_text']?.toString().toLowerCase(),
        contains('kyiv'),
      );
      expect(toolEval.json['deleted_tail_chars'], 0);
      expect(toolEval.json['deleted_tail_text'], '');
      final toolCalls = toolEval.json['tool_calls'] as List<dynamic>;
      expect(toolCalls, isNotEmpty);

      // 2. Multi-turn session_id persistence across turns
      final turn1 = await _httpPostJson(evalUri, <String, dynamic>{
        'prompt': 'First turn in persistent session.',
        'session_id': 'multi_turn_qa',
        'reset_session': true,
      });
      expect(turn1.statusCode, HttpStatus.ok);
      final chatKey1 = turn1.json['chat_key']?.toString() ?? '';
      expect(chatKey1.isNotEmpty, isTrue);

      final turn2 = await _httpPostJson(evalUri, <String, dynamic>{
        'prompt': 'Second turn in the same persistent session.',
        'session_id': 'multi_turn_qa',
        'reset_session': false,
      });
      expect(turn2.statusCode, HttpStatus.ok);
      final chatKey2 = turn2.json['chat_key']?.toString() ?? '';
      expect(chatKey2, chatKey1);

      final savedChat = engine.chatData.chats[chatKey1] as Map<String, dynamic>;
      final savedHistory =
          jsonDecode(savedChat['history'] as String) as List<dynamic>;
      final userMessages = savedHistory
          .where((m) => (m as Map)['user'] == 'User')
          .map((m) => (m as Map)['message']?.toString())
          .toList();
      expect(userMessages, contains('First turn in persistent session.'));
      expect(
        userMessages,
        contains('Second turn in the same persistent session.'),
      );
    });

    test('PaiosEvalTrace.finalizeCommit computes deleted_tail_chars and deleted_tail_text deterministically', () {
      final trace = PaiosEvalTrace(
        prompt: 'Test cutoff detection',
        sessionId: 'unit',
        chatKey: '0',
        modelVersion: 'demo',
        isDemoMode: true,
        isNanoV4: true,
      );
      const committed = 'First complete sentence is preserved.';
      const deletedTail = ' Second phrase that got trimmed';
      trace.finalizeCommit(
        rawUntrimmed: '$committed$deletedTail',
        committed: committed,
        elapsedMs: 250,
        tokens: 10,
      );
      expect(trace.deletedTailText, deletedTail);
      expect(trace.deletedTailChars, deletedTail.length);
      expect(trace.tokensPerSec, 40.0);
    });

    test('extractOpenAiToolCalls balances 1-2 extra or missing trailing braces/brackets', () {
      const allowed = <String>{'read_project_file'};

      // 1 extra trailing brace (observed live on Pixel 9 Pro gemini-nano-v3)
      final extraBrace = PaiosLocalAiServer.extractOpenAiToolCalls(
        '{"tool_calls":[{"name":"read_project_file","arguments":{"path":"pubspec.yaml"}}]}}',
        allowed,
      );
      expect(extraBrace, hasLength(1));
      expect(extraBrace.first['function']['name'], 'read_project_file');
      expect(
        jsonDecode(extraBrace.first['function']['arguments'] as String),
        <String, dynamic>{'path': 'pubspec.yaml'},
      );

      // 1 missing closing brace
      final missingBrace = PaiosLocalAiServer.extractOpenAiToolCalls(
        '{"tool_calls":[{"name":"read_project_file","arguments":{"path":"pubspec.yaml"}}]',
        allowed,
      );
      expect(missingBrace, hasLength(1));
      expect(missingBrace.first['function']['name'], 'read_project_file');
    });

    test('recentClients parses User-Agent labels, tracks request counts, ignores OPTIONS, and fires onStateChanged', () async {
      // Static User-Agent label parsing coverage
      expect(
        PaiosLocalAiServer.parseClientLabel('Android Studio/2024.3'),
        'Android Studio',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel('JetBrains-IntelliJ/2024.2'),
        'JetBrains',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel('Continue-VSCode/1.0'),
        'VS Code / Continue',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel('curl/8.7.1'),
        'curl',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel('python-httpx/0.27.0'),
        'Python',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel('Open-WebUI/0.5'),
        'Open WebUI',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel('Mozilla/5.0 Chrome/131.0'),
        'Browser',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel('CustomAgent/1.0'),
        'HTTP Client',
      );
      expect(
        PaiosLocalAiServer.parseClientLabel(''),
        'HTTP Client',
      );

      final server = PaiosLocalAiServer(engine: engine, port: 0);
      int stateChangeCount = 0;
      server.onStateChanged = () => stateChangeCount++;

      final started = await server.start(portOverride: 0, allowLanOverride: false);
      expect(started, isTrue);

      Future<int> sendReq(
        String method,
        String path, {
        String? userAgent,
        Map<String, dynamic>? jsonBody,
      }) async {
        final client = HttpClient();
        try {
          final uri = Uri.parse('http://127.0.0.1:${server.port}$path');
          final req = await client.openUrl(method, uri);
          if (userAgent != null) {
            req.headers.set(HttpHeaders.userAgentHeader, userAgent);
          }
          if (jsonBody != null) {
            req.headers.contentType =
                ContentType('application', 'json', charset: 'utf-8');
            req.write(jsonEncode(jsonBody));
          }
          final res = await req.close();
          await utf8.decoder.bind(res).join();
          return res.statusCode;
        } finally {
          client.close(force: true);
        }
      }

      try {
        // OPTIONS preflight should not record a client or increment requestsServed
        final optStatus = await sendReq(
          'OPTIONS',
          '/v1/models',
          userAgent: 'curl/8.7.1',
        );
        expect(optStatus, HttpStatus.noContent);
        expect(server.requestsServed, 0);
        expect(server.recentClients, isEmpty);

        // Two requests from curl
        expect(
          await sendReq('GET', '/health', userAgent: 'curl/8.7.1'),
          HttpStatus.ok,
        );
        expect(
          await sendReq('GET', '/health', userAgent: 'curl/8.7.1'),
          HttpStatus.ok,
        );
        expect(stateChangeCount, greaterThanOrEqualTo(2));
        expect(server.recentClients, hasLength(1));
        expect(server.recentClients.first.label, 'curl');
        expect(server.recentClients.first.userAgent, 'curl/8.7.1');
        expect(server.recentClients.first.requestCount, 2);
        expect(server.recentClients.first.ip, isNotEmpty);

        // Slight delay to guarantee distinct lastSeen ordering
        await Future<void>.delayed(const Duration(milliseconds: 5));

        // Request from Android Studio should move to index 0 (most-recently-seen first)
        expect(
          await sendReq(
            'GET',
            '/v1/models',
            userAgent: 'Android Studio/2024.3',
          ),
          HttpStatus.ok,
        );
        expect(server.recentClients, hasLength(2));
        expect(server.recentClients[0].label, 'Android Studio');
        expect(server.recentClients[0].requestCount, 1);
        expect(server.recentClients[1].label, 'curl');
        expect(server.recentClients[1].requestCount, 2);

        await Future<void>.delayed(const Duration(milliseconds: 5));

        // Generation request from Python client updates telemetry & resets active state
        final countBeforeGen = stateChangeCount;
        final chatStatus = await sendReq(
          'POST',
          '/v1/chat/completions',
          userAgent: 'python-httpx/0.27.0',
          jsonBody: <String, dynamic>{
            'model': 'paios-local',
            'stream': false,
            'messages': <Map<String, String>>[
              <String, String>{'role': 'user', 'content': 'Hello telemetry'},
            ],
          },
        );
        expect(chatStatus, HttpStatus.ok);
        expect(stateChangeCount, greaterThan(countBeforeGen));
        expect(server.isHandlingRequest, isFalse);
        expect(server.activeRequestEndpoint, isNull);
        expect(server.activeRequestClient, isNull);
        expect(server.recentClients.first.label, 'Python');
        expect(server.recentClients.first.requestCount, 1);
      } finally {
        await server.stop();
      }
    });

    test('GET /paios/v1/chats and GET /paios/v1/chats/<id> return sorted metadata and decoded history', () async {
      final port = engine.localServerPort;
      engine.chatData.chats['0'] = <String, dynamic>{
        'name': 'Ignored zero',
        'updated': '9999999999999',
        'history': '[]',
      };
      engine.chatData.chats['testing'] = <String, dynamic>{
        'name': 'Ignored testing',
        'updated': '9999999999998',
        'history': '[]',
      };
      engine.chatData.chats['chat_old'] = <String, dynamic>{
        'name': 'Older Chat',
        'tokens': '12',
        'messageCount': 2,
        'pinned': false,
        'isArchived': false,
        'promptId': 'default',
        'created': '1700000001000',
        'updated': '1700000002000',
        'history': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'user': 'User', 'message': 'Hello old'},
          <String, dynamic>{'user': 'Gemini', 'message': 'Hi old'},
        ]),
      };
      engine.chatData.chats['chat_new'] = <String, dynamic>{
        'name': 'Newer Chat',
        'tokens': '25',
        'messageCount': 2,
        'pinned': false,
        'isArchived': false,
        'promptId': 'default',
        'created': '1700000003000',
        'updated': '1700000005000',
        'history': <Map<String, dynamic>>[
          <String, dynamic>{'user': 'User', 'message': 'Hello new'},
          <String, dynamic>{'user': 'Gemini', 'message': 'Hi new'},
        ],
      };
      engine.chatData.chats['chat_pinned'] = <String, dynamic>{
        'name': 'Pinned Chat',
        'tokens': '8',
        'messageCount': 1,
        'pinned': true,
        'isArchived': false,
        'promptId': 'default',
        'created': '1700000000100',
        'updated': '1700000000500',
        'history': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'user': 'User', 'message': 'Pinned note'},
        ]),
      };

      // 1. List endpoint: skips '0' and 'testing', pinned first then updated desc, omits history
      final listRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats'),
      );
      expect(listRes.statusCode, HttpStatus.ok);
      final chats = listRes.json['chats'] as List<dynamic>;
      expect(chats, hasLength(3));
      expect(
        chats.map((c) => (c as Map)['id']).toList(),
        <String>['chat_pinned', 'chat_new', 'chat_old'],
      );
      for (final item in chats) {
        final map = item as Map<String, dynamic>;
        expect(map.containsKey('history'), isFalse);
        expect(map.containsKey('name'), isTrue);
        expect(map.containsKey('tokens'), isTrue);
        expect(map.containsKey('messageCount'), isTrue);
        expect(map.containsKey('pinned'), isTrue);
        expect(map.containsKey('isArchived'), isTrue);
        expect(map.containsKey('promptId'), isTrue);
        expect(map.containsKey('created'), isTrue);
        expect(map.containsKey('updated'), isTrue);
      }

      // 2. Detail endpoint for existing chat (JSON string history -> decoded List)
      final detailRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_old'),
      );
      expect(detailRes.statusCode, HttpStatus.ok);
      final chat = detailRes.json['chat'] as Map<String, dynamic>;
      expect(chat['id'], 'chat_old');
      expect(chat['name'], 'Older Chat');
      expect(chat['history'], isA<List>());
      final history = chat['history'] as List<dynamic>;
      expect(history, hasLength(2));
      expect((history.first as Map)['message'], 'Hello old');

      // 3. Detail endpoint for existing chat with List history
      final listHistoryRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_new'),
      );
      expect(listHistoryRes.statusCode, HttpStatus.ok);
      expect(
        ((listHistoryRes.json['chat'] as Map)['history'] as List),
        hasLength(2),
      );

      // 4. Detail endpoint for nonexistent chat -> 404
      final missingRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/nonexistent_id'),
      );
      expect(missingRes.statusCode, HttpStatus.notFound);
      expect(missingRes.json['error'], isA<Map>());
    });

    test('GET / serves HTML Web UI (or fallback), respects webUiEnabled, and honors X-PAIOS-Client header', () async {
      final server = PaiosLocalAiServer(engine: engine, port: 0);
      final started = await server.start(portOverride: 0, allowLanOverride: false);
      expect(started, isTrue);

      try {
        // 1. Default webUiEnabled == true: GET / returns 200 text/html
        expect(server.webUiEnabled, isTrue);
        final rootRes = await _httpGetRaw(
          Uri.parse('http://127.0.0.1:${server.port}/'),
          headers: <String, String>{
            HttpHeaders.userAgentHeader: 'Mozilla/5.0 Chrome/131.0',
            'X-PAIOS-Client': 'PAIOS Web UI',
          },
        );
        expect(rootRes.statusCode, HttpStatus.ok);
        expect(rootRes.headers.contentType?.mimeType, 'text/html');
        expect(
          rootRes.headers.value('access-control-allow-headers'),
          contains('X-PAIOS-Client'),
        );
        expect(server.recentClients, isNotEmpty);
        expect(server.recentClients.first.label, 'PAIOS Web UI');

        // 2. /health includes webUiEnabled
        final healthEnabled = await _httpGetJson(
          Uri.parse('http://127.0.0.1:${server.port}/health'),
        );
        expect(healthEnabled.statusCode, HttpStatus.ok);
        expect(healthEnabled.json['webUiEnabled'], isTrue);

        // 3. When webUiEnabled == false, GET / returns 404 JSON API-only response
        server.webUiEnabled = false;
        final healthDisabled = await _httpGetJson(
          Uri.parse('http://127.0.0.1:${server.port}/health'),
        );
        expect(healthDisabled.json['webUiEnabled'], isFalse);

        final disabledRoot = await _httpGetJson(
          Uri.parse('http://127.0.0.1:${server.port}/'),
        );
        expect(disabledRoot.statusCode, HttpStatus.notFound);
        expect(disabledRoot.json['error'], isA<Map>());
      } finally {
        await server.stop();
      }
    });

    test('GET /health exposes activeModelName and live themeSnapshot, and GET / triggers onExternalClientConnected', () async {
      final port = engine.localServerPort;
      const scheme = ColorScheme.dark(
        primary: Color(0xFF123456),
        onPrimary: Color(0xFFFFFFFF),
        primaryContainer: Color(0xFF234567),
        onPrimaryContainer: Color(0xFFE0F2FE),
        secondary: Color(0xFF345678),
        onSecondary: Color(0xFF000000),
        secondaryContainer: Color(0xFF456789),
        onSecondaryContainer: Color(0xFFF0F9FF),
        tertiary: Color(0xFF56789A),
        onTertiary: Color(0xFF111111),
        surface: Color(0xFF101214),
        surfaceContainer: Color(0xFF181A1D),
        surfaceContainerHigh: Color(0xFF202226),
        onSurface: Color(0xFFE6E8EC),
        onSurfaceVariant: Color(0xFFA0A4AB),
        outlineVariant: Color(0xFF3A3E45),
        error: Color(0xFFFF5555),
        onError: Color(0xFF220000),
      );

      engine.updateThemeSnapshot(scheme);

      int externalClientHits = 0;
      engine.onExternalClientConnected = () {
        externalClientHits++;
      };

      // 1. /health returns activeModelName, autoDashboard, and theme hex map (and does not trigger callback)
      final healthRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/health'),
      );
      expect(healthRes.statusCode, HttpStatus.ok);
      expect(healthRes.json['activeModelName'], 'paios-demo-sim');
      expect(healthRes.json['autoDashboard'], isTrue);
      final theme = healthRes.json['theme'] as Map<String, dynamic>;
      expect(theme['brightness'], 'dark');
      expect(theme['primary'], '#FF123456');
      expect(theme['onPrimary'], '#FFFFFFFF');
      expect(theme['primaryContainer'], '#FF234567');
      expect(theme['onPrimaryContainer'], '#FFE0F2FE');
      expect(theme['secondary'], '#FF345678');
      expect(theme['onSecondary'], '#FF000000');
      expect(theme['secondaryContainer'], '#FF456789');
      expect(theme['onSecondaryContainer'], '#FFF0F9FF');
      expect(theme['tertiary'], '#FF56789A');
      expect(theme['onTertiary'], '#FF111111');
      expect(theme['surface'], '#FF101214');
      expect(theme['surfaceContainer'], '#FF181A1D');
      expect(theme['surfaceContainerHigh'], '#FF202226');
      expect(theme['onSurface'], '#FFE6E8EC');
      expect(theme['onSurfaceVariant'], '#FFA0A4AB');
      expect(theme['outlineVariant'], '#FF3A3E45');
      expect(theme['error'], '#FFFF5555');
      expect(theme['onError'], '#FF220000');
      expect(externalClientHits, 0);

      // 2. GET / fires onExternalClientConnected when localServerAutoDashboard is true
      final rootRes = await _httpGetRaw(
        Uri.parse('http://127.0.0.1:$port/'),
      );
      expect(rootRes.statusCode, HttpStatus.ok);
      expect(externalClientHits, 1);

      // 3. Disabling localServerAutoDashboard suppresses callback and reflects in /health
      await engine.setLocalServerAutoDashboard(false);
      final healthOff = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/health'),
      );
      expect(healthOff.json['autoDashboard'], isFalse);

      await _httpGetRaw(Uri.parse('http://127.0.0.1:$port/'));
      expect(externalClientHits, 1);
    });

    test('python -m py_compile scripts/paios_eval_runner.py passes with exit code 0', () async {
      final result = await Process.run(
        'python',
        <String>['-m', 'py_compile', 'scripts/paios_eval_runner.py'],
      );
      expect(
        result.exitCode,
        0,
        reason: 'py_compile stderr: ${result.stderr}',
      );
    });
  });
}
