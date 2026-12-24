import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/services/local_ai_server.dart';
import 'package:hive/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<({int statusCode, List<int> bytes, HttpHeaders headers})> _httpGetBytes(
  Uri uri, {
  Map<String, String>? headers,
}) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    headers?.forEach((k, v) => req.headers.set(k, v));
    final res = await req.close();
    final bytes = <int>[];
    await for (final chunk in res) {
      bytes.addAll(chunk);
    }
    return (
      statusCode: res.statusCode,
      bytes: bytes,
      headers: res.headers,
    );
  } finally {
    client.close(force: true);
  }
}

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
    _httpGetJson(
  Uri uri, {
  Map<String, String>? headers,
}) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    headers?.forEach((k, v) => req.headers.set(k, v));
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
    _httpPostJson(
  Uri uri,
  Map<String, dynamic> payload, {
  Map<String, String>? headers,
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri);
    req.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    headers?.forEach((k, v) => req.headers.set(k, v));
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
  Map<String, dynamic> payload, {
  Map<String, String>? headers,
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri);
    req.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    headers?.forEach((k, v) => req.headers.set(k, v));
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

    Map<String, String> authHeaders([
      PaiosLocalAiServer? target,
      Map<String, String>? extra,
    ]) {
      final token = (target ?? engine.localAiServer).apiToken;
      return <String, String>{
        HttpHeaders.authorizationHeader: 'Bearer $token',
        if (extra != null) ...extra,
      };
    }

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

      final unauthStatusRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/status'),
      );
      expect(unauthStatusRes.statusCode, HttpStatus.unauthorized);

      final unauthModelsRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/v1/models'),
      );
      expect(unauthModelsRes.statusCode, HttpStatus.unauthorized);

      final origin = 'http://127.0.0.1:$port';
      final statusRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/status'),
        headers: authHeaders(null, <String, String>{'Origin': origin}),
      );
      expect(statusRes.statusCode, HttpStatus.ok);
      expect(
        statusRes.headers.value('access-control-allow-origin'),
        origin,
      );
      expect(
        statusRes.headers.value('vary')?.toLowerCase(),
        contains('origin'),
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
        headers: authHeaders(),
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
      final syncRes = await _httpPostJson(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': false,
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'user',
              'content': 'Summarize adaptive layout clarity in PAIOS.',
            },
          ],
        },
        headers: authHeaders(),
      );
      expect(syncRes.statusCode, HttpStatus.ok);
      expect(syncRes.json['object'], 'chat.completion');
      final choices = syncRes.json['choices'] as List<dynamic>;
      expect(choices, isNotEmpty);
      final message = (choices.first as Map)['message'] as Map;
      final content = message['content']?.toString() ?? '';
      expect(content.toLowerCase(), contains('lorem ipsum'));

      final trace = syncRes.json['paios_trace'] as Map<String, dynamic>;
      expect(trace['committed_text'], content);
      expect(syncRes.json['paios_chat_id'], trace['chat_key']);
      expect(syncRes.json['paios_chat_id']?.toString().isNotEmpty, isTrue);
      expect(trace['raw_chunks'], isA<List>());
      expect((trace['raw_chunks'] as List).isNotEmpty, isTrue);
      expect(trace['deleted_tail_chars'], 0);
      expect(trace['deleted_tail_text'], '');

      // 2. Streaming SSE (stream: true)
      final sseRes = await _httpPostRaw(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': true,
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'user',
              'content': 'Generate a quick demo summary.',
            },
          ],
        },
        headers: authHeaders(),
      );
      expect(sseRes.statusCode, HttpStatus.ok);
      expect(
        sseRes.headers.contentType?.mimeType,
        'text/event-stream',
      );
      expect(
        sseRes.headers.value(HttpHeaders.contentEncodingHeader),
        'identity',
      );
      expect(sseRes.rawText, contains('data: [DONE]'));

      final accumulated = StringBuffer();
      Map<String, dynamic>? finalTrace;
      String? finalPaiosChatId;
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
        if (parsed['paios_chat_id'] != null) {
          finalPaiosChatId = parsed['paios_chat_id'].toString();
        }
      }
      expect(accumulated.toString().toLowerCase(), contains('lorem ipsum'));
      expect(finalTrace, isNotNull);
      expect(finalTrace!['committed_text'], accumulated.toString());
      expect(finalPaiosChatId, finalTrace['chat_key']);
      expect(finalPaiosChatId?.isNotEmpty, isTrue);
    });

    test('POST /v1/chat/completions (stream: true) emits live paios_tool_call and paios_tool_result SSE deltas in PAIOS Agent mode', () async {
      final port = engine.localServerPort;
      final endpoint = Uri.parse('http://127.0.0.1:$port/v1/chat/completions');

      final sseRes = await _httpPostRaw(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': true,
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'user',
              'content': 'Check the weather forecast in Kyiv using a tool.',
            },
          ],
        },
        headers: authHeaders(),
      );
      expect(sseRes.statusCode, HttpStatus.ok);
      expect(sseRes.headers.contentType?.mimeType, 'text/event-stream');
      expect(
        sseRes.headers.value(HttpHeaders.contentEncodingHeader),
        'identity',
      );
      expect(sseRes.rawText, contains('data: [DONE]'));

      final toolCalls = <Map<String, dynamic>>[];
      final toolResults = <Map<String, dynamic>>[];
      final accumulated = StringBuffer();
      for (final line in sseRes.rawText.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        final payload = trimmed.substring(5).trim();
        if (payload == '[DONE]' || payload.isEmpty) continue;
        final parsed = jsonDecode(payload) as Map<String, dynamic>;
        final cList = parsed['choices'] as List<dynamic>?;
        if (cList == null || cList.isEmpty) continue;
        final choice = cList.first as Map<String, dynamic>;
        final delta = choice['delta'] as Map<String, dynamic>?;
        if (delta == null) continue;
        if (delta['paios_tool_call'] is Map) {
          expect(choice['finish_reason'], isNull);
          toolCalls.add(Map<String, dynamic>.from(delta['paios_tool_call'] as Map));
        }
        if (delta['paios_tool_result'] is Map) {
          expect(choice['finish_reason'], isNull);
          toolResults.add(
            Map<String, dynamic>.from(delta['paios_tool_result'] as Map),
          );
        }
        final chunkText = delta['content']?.toString() ?? '';
        accumulated.write(chunkText);
      }

      expect(toolCalls, isNotEmpty);
      expect(toolCalls.first['app']?.toString().isNotEmpty, isTrue);
      expect(toolCalls.first['tool']?.toString().isNotEmpty, isTrue);
      expect(toolCalls.first['arguments'], isA<Map>());

      expect(toolResults, isNotEmpty);
      expect(toolResults.first['app']?.toString().isNotEmpty, isTrue);
      expect(toolResults.first['tool']?.toString().isNotEmpty, isTrue);
      expect(toolResults.first['result'], isNotNull);

      expect(accumulated.toString().toLowerCase(), contains('kyiv'));
    });

    test('POST /v1/completions supports non-streaming, SSE streaming, stop sequences, and rejects missing/empty prompt', () async {
      final port = engine.localServerPort;
      final endpoint = Uri.parse('http://127.0.0.1:$port/v1/completions');

      // 1. Missing or empty prompt -> 400 invalid_request_error
      final missingPromptRes = await _httpPostJson(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
        },
        headers: authHeaders(),
      );
      expect(missingPromptRes.statusCode, HttpStatus.badRequest);
      expect(
        (missingPromptRes.json['error'] as Map?)?['type'],
        'invalid_request_error',
      );

      final emptyPromptRes = await _httpPostJson(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'prompt': '   ',
        },
        headers: authHeaders(),
      );
      expect(emptyPromptRes.statusCode, HttpStatus.badRequest);
      expect(
        (emptyPromptRes.json['error'] as Map?)?['type'],
        'invalid_request_error',
      );

      // 2. Non-streaming (stream: false) with list prompt
      final syncRes = await _httpPostJson(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': false,
          'prompt': <String>['Complete this line:', 'PAIOS local server test.'],
        },
        headers: authHeaders(),
      );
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
      final stopRes = await _httpPostJson(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': false,
          'prompt': 'Generate demo text.',
          'stop': 'ipsum',
        },
        headers: authHeaders(),
      );
      expect(stopRes.statusCode, HttpStatus.ok);
      final stoppedText =
          ((stopRes.json['choices'] as List).first as Map)['text']?.toString() ??
              '';
      expect(stoppedText.toLowerCase(), contains('lorem'));
      expect(stoppedText.toLowerCase(), isNot(contains('ipsum')));

      // 4. Streaming SSE (stream: true)
      final sseRes = await _httpPostRaw(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': true,
          'prompt': 'Stream a legacy text completion.',
        },
        headers: authHeaders(),
      );
      expect(sseRes.statusCode, HttpStatus.ok);
      expect(
        sseRes.headers.contentType?.mimeType,
        'text/event-stream',
      );
      expect(
        sseRes.headers.value(HttpHeaders.contentEncodingHeader),
        'identity',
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
      final toolEval = await _httpPostJson(
        evalUri,
        <String, dynamic>{
          'prompt': 'Check the weather forecast in Kyiv using a tool.',
          'session_id': 'qa_tool_session',
          'reset_session': true,
          'stream_events': false,
        },
        headers: authHeaders(),
      );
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
      final turn1 = await _httpPostJson(
        evalUri,
        <String, dynamic>{
          'prompt': 'First turn in persistent session.',
          'session_id': 'multi_turn_qa',
          'reset_session': true,
        },
        headers: authHeaders(),
      );
      expect(turn1.statusCode, HttpStatus.ok);
      final chatKey1 = turn1.json['chat_key']?.toString() ?? '';
      expect(chatKey1.isNotEmpty, isTrue);

      final turn2 = await _httpPostJson(
        evalUri,
        <String, dynamic>{
          'prompt': 'Second turn in the same persistent session.',
          'session_id': 'multi_turn_qa',
          'reset_session': false,
        },
        headers: authHeaders(),
      );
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
          req.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer ${server.apiToken}',
          );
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
        headers: authHeaders(),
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
        headers: authHeaders(),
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
        headers: authHeaders(),
      );
      expect(listHistoryRes.statusCode, HttpStatus.ok);
      expect(
        ((listHistoryRes.json['chat'] as Map)['history'] as List),
        hasLength(2),
      );

      // 4. Detail endpoint for nonexistent chat -> 404
      final missingRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/nonexistent_id'),
        headers: authHeaders(),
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

    test('GET /paios/v1/theme exposes live themeSnapshot, GET /health stays lean without theme, and GET / triggers onExternalClientConnected', () async {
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

      // 1. /health returns activeModelName, autoDashboard, webUiEnabled without theme (and does not trigger callback)
      final healthRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/health'),
      );
      expect(healthRes.statusCode, HttpStatus.ok);
      expect(healthRes.json['activeModelName'], 'paios-demo-sim');
      expect(healthRes.json['autoDashboard'], isTrue);
      expect(healthRes.json['webUiEnabled'], isTrue);
      expect(healthRes.json.containsKey('theme'), isFalse);
      expect(externalClientHits, 0);

      // 2. Dedicated GET /paios/v1/theme returns the live themeSnapshot
      final themeRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/theme'),
        headers: authHeaders(),
      );
      expect(themeRes.statusCode, HttpStatus.ok);
      final theme = themeRes.json['theme'] as Map<String, dynamic>;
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

      // 3. GET / fires onExternalClientConnected when localServerAutoDashboard is true
      final rootRes = await _httpGetRaw(
        Uri.parse('http://127.0.0.1:$port/'),
      );
      expect(rootRes.statusCode, HttpStatus.ok);
      expect(externalClientHits, 1);

      // 4. Disabling localServerAutoDashboard suppresses callback and reflects in /health
      await engine.setLocalServerAutoDashboard(false);
      final healthOff = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/health'),
      );
      expect(healthOff.json['autoDashboard'], isFalse);

      await _httpGetRaw(Uri.parse('http://127.0.0.1:$port/'));
      expect(externalClientHits, 1);
    });

    test('GET /paios/v1/chats/<id>/image/<idx> serves valid chat images and returns 404 for missing index/file', () async {
      final port = engine.localServerPort;
      final pngFile = File('${tempDir.path}${Platform.pathSeparator}sample.png');
      final samplePngBytes = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
      await pngFile.writeAsBytes(samplePngBytes, flush: true);

      final missingFilePath =
          '${tempDir.path}${Platform.pathSeparator}does_not_exist.jpg';

      final storedHistory = <Map<String, dynamic>>[
        <String, dynamic>{
          'user': 'User',
          'message': 'Look at this photo',
          'imagePath': pngFile.path,
        },
        <String, dynamic>{
          'user': 'Gemini',
          'message': 'Nice image!',
        },
        <String, dynamic>{
          'user': 'User',
          'message': 'Missing file attachment',
          'imagePath': missingFilePath,
        },
      ];

      engine.chatData.chats['chat_img'] = <String, dynamic>{
        'name': 'Image Chat',
        'tokens': '10',
        'messageCount': storedHistory.length,
        'pinned': false,
        'isArchived': false,
        'promptId': 'default',
        'created': '1700000010000',
        'updated': '1700000010000',
        'history': storedHistory,
      };

      // 1. GET /paios/v1/chats/<id> adds imageUrl only for existing image files and does not mutate Hive
      final detailRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_img'),
        headers: authHeaders(),
      );
      expect(detailRes.statusCode, HttpStatus.ok);
      final history =
          (detailRes.json['chat'] as Map<String, dynamic>)['history'] as List<dynamic>;
      expect(
        (history[0] as Map)['imageUrl'],
        '/paios/v1/chats/chat_img/image/0',
      );
      expect((history[1] as Map).containsKey('imageUrl'), isFalse);
      expect((history[2] as Map).containsKey('imageUrl'), isFalse);
      // Original stored map in memory must not be mutated
      expect(storedHistory[0].containsKey('imageUrl'), isFalse);

      // 2. Valid image index returns 200 with image/png bytes
      final imgRes = await _httpGetBytes(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_img/image/0'),
        headers: authHeaders(),
      );
      expect(imgRes.statusCode, HttpStatus.ok);
      expect(imgRes.headers.contentType?.mimeType, 'image/png');
      expect(imgRes.bytes, samplePngBytes);

      // 3. Missing/invalid cases return 404
      final noImageRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_img/image/1'),
        headers: authHeaders(),
      );
      expect(noImageRes.statusCode, HttpStatus.notFound);

      final missingFileRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_img/image/2'),
        headers: authHeaders(),
      );
      expect(missingFileRes.statusCode, HttpStatus.notFound);

      final oobRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_img/image/99'),
        headers: authHeaders(),
      );
      expect(oobRes.statusCode, HttpStatus.notFound);

      final badIndexRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/chat_img/image/abc'),
        headers: authHeaders(),
      );
      expect(badIndexRes.statusCode, HttpStatus.notFound);

      final missingChatRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats/nope/image/0'),
        headers: authHeaders(),
      );
      expect(missingChatRes.statusCode, HttpStatus.notFound);
    });

    test('Web UI sessions auto-title chats and existing phone chat IDs can be continued directly', () async {
      final port = engine.localServerPort;
      final endpoint = Uri.parse('http://127.0.0.1:$port/v1/chat/completions');

      // 1. New Web UI session gets a clean title (not "Local API (web_...)")
      final webRes = await _httpPostJson(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': false,
          'session_id': 'web_session_42',
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'user',
              'content': 'Explain adaptive layout clarity in PAIOS',
            },
          ],
        },
        headers: authHeaders(),
      );
      expect(webRes.statusCode, HttpStatus.ok);
      final webChatId = webRes.json['paios_chat_id']?.toString() ?? '';
      expect(webChatId.isNotEmpty, isTrue);
      // Allow background title generation microtask to settle
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final webChat = engine.chatData.chats[webChatId] as Map<String, dynamic>;
      final webChatName = webChat['name']?.toString() ?? '';
      expect(webChatName.isNotEmpty, isTrue);
      expect(webChatName, isNot(startsWith('Local API (')));

      // 2. Continuing an existing phone chat by passing its chat ID as session_id appends directly
      engine.chatData.chats['phone_chat_123'] = <String, dynamic>{
        'name': 'Existing Phone Chat',
        'tokens': '5',
        'messageCount': 2,
        'pinned': false,
        'isArchived': false,
        'promptId': 'default',
        'created': '1700000001000',
        'updated': '1700000002000',
        'history': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{'user': 'User', 'message': 'Original phone prompt'},
          <String, dynamic>{'user': 'Gemini', 'message': 'Original phone reply'},
        ]),
      };

      final contRes = await _httpPostJson(
        endpoint,
        <String, dynamic>{
          'model': 'paios-local',
          'stream': false,
          'session_id': 'phone_chat_123',
          'messages': <Map<String, String>>[
            <String, String>{
              'role': 'user',
              'content': 'Follow-up from Web UI',
            },
          ],
        },
        headers: authHeaders(),
      );
      expect(contRes.statusCode, HttpStatus.ok);
      expect(contRes.json['paios_chat_id'], 'phone_chat_123');
      final updatedPhoneChat =
          engine.chatData.chats['phone_chat_123'] as Map<String, dynamic>;
      expect(updatedPhoneChat['name'], 'Existing Phone Chat');
      final updatedHistory =
          jsonDecode(updatedPhoneChat['history'] as String) as List<dynamic>;
      expect(
        updatedHistory.any((m) => (m as Map)['message'] == 'Original phone prompt'),
        isTrue,
      );
      expect(
        updatedHistory.any((m) => (m as Map)['message'] == 'Follow-up from Web UI'),
        isTrue,
      );
    });

    test('GET /paios/v1/events streams event: connected and immediately receives broadcastEvent chat_updated', () async {
      final port = engine.localServerPort;
      final client = HttpClient();
      StreamSubscription<String>? sub;
      try {
        final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/paios/v1/events'),
        );
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${engine.localAiServer.apiToken}',
        );
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        expect(res.headers.contentType?.mimeType, 'text/event-stream');

        final buffer = StringBuffer();
        final connectedCompleter = Completer<void>();
        final updatedCompleter = Completer<void>();

        sub = utf8.decoder.bind(res).listen((chunk) {
          buffer.write(chunk);
          final text = buffer.toString();
          if (!connectedCompleter.isCompleted &&
              text.contains('event: connected\ndata: {"ok":true}\n\n')) {
            connectedCompleter.complete();
          }
          if (!updatedCompleter.isCompleted &&
              text.contains(
                'event: chat_updated\ndata: {"chatId":"chat_sse_42"}\n\n',
              )) {
            updatedCompleter.complete();
          }
        });

        await connectedCompleter.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw TimeoutException(
            'connected timeout; buffer=${jsonEncode(buffer.toString())}',
          ),
        );

        engine.localAiServer.broadcastEvent(
          'chat_updated',
          <String, dynamic>{'chatId': 'chat_sse_42'},
        );

        await updatedCompleter.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw TimeoutException(
            'updated timeout; buffer=${jsonEncode(buffer.toString())}',
          ),
        );
        expect(
          buffer.toString(),
          contains('event: chat_updated\ndata: {"chatId":"chat_sse_42"}\n\n'),
        );
      } finally {
        await sub?.cancel();
        client.close(force: true);
      }
    });

    test('GET /paios/v1/chats does not fire onExternalClientConnected and recordPhoneUserInteraction gates isPhoneIdleForAmbientDashboard', () async {
      final port = engine.localServerPort;
      int externalClientHits = 0;
      engine.onExternalClientConnected = () {
        externalClientHits++;
      };

      final webUiHeaders = authHeaders(null, const <String, String>{
        'X-PAIOS-Client': 'PAIOS Web UI',
      });

      final chatsRes = await _httpGetRaw(
        Uri.parse('http://127.0.0.1:$port/paios/v1/chats'),
        headers: webUiHeaders,
      );
      expect(chatsRes.statusCode, HttpStatus.ok);
      expect(externalClientHits, 0);

      final themeRes = await _httpGetRaw(
        Uri.parse('http://127.0.0.1:$port/paios/v1/theme'),
        headers: webUiHeaders,
      );
      expect(themeRes.statusCode, HttpStatus.ok);
      expect(externalClientHits, 0);

      final healthRes = await _httpGetRaw(
        Uri.parse('http://127.0.0.1:$port/health'),
        headers: webUiHeaders,
      );
      expect(healthRes.statusCode, HttpStatus.ok);
      expect(externalClientHits, 0);

      // Phone inactivity gate starts idle (true) and becomes false on user interaction
      expect(engine.isPhoneIdleForAmbientDashboard, isTrue);
      engine.recordPhoneUserInteraction();
      expect(engine.isPhoneIdleForAmbientDashboard, isFalse);
    });

    test('GET /paios/v1/config returns unified config, excludes external client callback, and setAppInBackground/theme updates broadcast config_changed', () async {
      final port = engine.localServerPort;
      const darkScheme = ColorScheme.dark(
        primary: Color(0xFF123456),
        onPrimary: Color(0xFFFFFFFF),
      );
      const lightScheme = ColorScheme.light(
        primary: Color(0xFF654321),
        onPrimary: Color(0xFF000000),
      );
      engine.updateThemeSnapshot(darkScheme);

      int externalClientHits = 0;
      engine.onExternalClientConnected = () {
        externalClientHits++;
      };

      // 1. Initial GET /paios/v1/config returns unified config and does not fire external client callback
      final initialRes = await _httpGetJson(
        Uri.parse('http://127.0.0.1:$port/paios/v1/config'),
        headers: authHeaders(),
      );
      expect(initialRes.statusCode, HttpStatus.ok);
      expect(externalClientHits, 0);
      expect(initialRes.json['theme'], isA<Map>());
      expect((initialRes.json['theme'] as Map)['brightness'], 'dark');
      expect((initialRes.json['theme'] as Map)['primary'], '#FF123456');
      expect(initialRes.json['locale'], engine.dict.locale);
      expect(initialRes.json['activeModelName'], 'paios-demo-sim');
      expect(initialRes.json['isDemoMode'], isTrue);
      expect(initialRes.json['isBackgrounded'], isFalse);

      // 2. Subscribe to /paios/v1/events and verify setAppInBackground(true) + theme change broadcast config_changed
      final client = HttpClient();
      StreamSubscription<String>? sub;
      try {
        final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/paios/v1/events'),
        );
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${engine.localAiServer.apiToken}',
        );
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);

        final buffer = StringBuffer();
        final connectedCompleter = Completer<void>();
        final bgCompleter = Completer<void>();
        final themeCompleter = Completer<void>();

        sub = utf8.decoder.bind(res).listen((chunk) {
          buffer.write(chunk);
          final text = buffer.toString();
          if (!connectedCompleter.isCompleted &&
              text.contains('event: connected\ndata: {"ok":true}\n\n')) {
            connectedCompleter.complete();
          }
          if (!bgCompleter.isCompleted &&
              text.contains(
                'event: config_changed\ndata: {"reason":"lifecycle","isBackgrounded":true}\n\n',
              )) {
            bgCompleter.complete();
          }
          if (!themeCompleter.isCompleted &&
              text.contains(
                'event: config_changed\ndata: {"reason":"theme"}\n\n',
              )) {
            themeCompleter.complete();
          }
        });

        await connectedCompleter.future.timeout(const Duration(seconds: 5));

        engine.setAppInBackground(true);
        await bgCompleter.future.timeout(const Duration(seconds: 5));

        final bgConfigRes = await _httpGetJson(
          Uri.parse('http://127.0.0.1:$port/paios/v1/config'),
          headers: authHeaders(),
        );
        expect(bgConfigRes.statusCode, HttpStatus.ok);
        expect(bgConfigRes.json['isBackgrounded'], isTrue);

        // Identical theme snapshot must not broadcast; changed theme must broadcast once
        engine.updateThemeSnapshot(darkScheme);
        engine.updateThemeSnapshot(lightScheme);
        engine.updateThemeSnapshot(lightScheme);
        await themeCompleter.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final themeMatches = RegExp(
          r'event: config_changed\ndata: \{"reason":"theme"\}\n\n',
        ).allMatches(buffer.toString()).length;
        expect(themeMatches, 1);

        engine.setAppInBackground(false);
        final fgConfigRes = await _httpGetJson(
          Uri.parse('http://127.0.0.1:$port/paios/v1/config'),
          headers: authHeaders(),
        );
        expect(fgConfigRes.statusCode, HttpStatus.ok);
        expect(fgConfigRes.json['isBackgrounded'], isFalse);
      } finally {
        await sub?.cancel();
        client.close(force: true);
      }
    });

    test('POST /v1/chat/completions with X-PAIOS-Client: PAIOS Web UI logs privacy-safe web_ui analytics event without prompt text', () async {
      final port = engine.localServerPort;
      final client = HttpClient();
      const secretPrompt = 'Super secret prompt text 9876543210';
      try {
        final req = await client.postUrl(
          Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
        );
        req.headers.contentType =
            ContentType('application', 'json', charset: 'utf-8');
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${engine.localAiServer.apiToken}',
        );
        req.headers.set('X-PAIOS-Client', 'PAIOS Web UI');
        req.write(jsonEncode(<String, dynamic>{
          'model': 'paios-local',
          'stream': false,
          'messages': <Map<String, String>>[
            <String, String>{'role': 'user', 'content': secretPrompt},
          ],
        }));
        final res = await req.close();
        await utf8.decoder.bind(res).join();
        expect(res.statusCode, HttpStatus.ok);
      } finally {
        client.close(force: true);
      }

      final webUiLogs = engine.logger.logs
          .where((e) => e['thread'] == 'local_server' && e['type'] == 'web_ui')
          .toList();
      expect(webUiLogs, isNotEmpty);
      expect(
        webUiLogs.last['message']?.toString(),
        contains('source=web_ui'),
      );
      expect(
        webUiLogs.last['message']?.toString(),
        isNot(contains(secretPrompt)),
      );
    });

    test('POST /v1/chat/completions ingests multimodal base64 image_url and serves persisted image via GET /paios/v1/chats/<id>', () async {
      final port = engine.localServerPort;
      const valid1x1PngBase64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
      final expectedBytes = base64Decode(valid1x1PngBase64);

      final res = await _httpPostJson(
        Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
        <String, dynamic>{
          'model': 'paios-local',
          'stream': false,
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{
              'role': 'user',
              'content': <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'text',
                  'text': 'Describe this attached 1x1 PNG image.',
                },
                <String, dynamic>{
                  'type': 'image_url',
                  'image_url': <String, dynamic>{
                    'url': 'data:image/png;base64,$valid1x1PngBase64',
                  },
                },
              ],
            },
          ],
        },
        headers: authHeaders(),
      );

      expect(res.statusCode, HttpStatus.ok);
      final chatId = res.json['paios_chat_id']?.toString() ?? '';
      expect(chatId.isNotEmpty, isTrue);

      final detailRes = await _httpGetJson(
        Uri.parse(
          'http://127.0.0.1:$port/paios/v1/chats/${Uri.encodeComponent(chatId)}',
        ),
        headers: authHeaders(),
      );
      expect(detailRes.statusCode, HttpStatus.ok);
      final chat = detailRes.json['chat'] as Map<String, dynamic>;
      final history = chat['history'] as List<dynamic>;
      expect(history, isNotEmpty);

      final userIdx = history.indexWhere((m) => (m as Map)['user'] == 'User');
      expect(userIdx, greaterThanOrEqualTo(0));
      final userMsg = history[userIdx] as Map<String, dynamic>;
      expect(userMsg['message'], 'Describe this attached 1x1 PNG image.');
      final imageUrl = userMsg['imageUrl']?.toString() ?? '';
      expect(
        imageUrl,
        '/paios/v1/chats/${Uri.encodeComponent(chatId)}/image/$userIdx',
      );

      final imgRes = await _httpGetBytes(
        Uri.parse('http://127.0.0.1:$port$imageUrl'),
        headers: authHeaders(),
      );
      expect(imgRes.statusCode, HttpStatus.ok);
      expect(imgRes.bytes, expectedBytes);
    });

    test('Background 503 guard invokes onBackgroundInferenceBlocked with client label', () async {
      final port = engine.localServerPort;
      final blockedClients = <String>[];
      engine.onBackgroundInferenceBlocked = (client) {
        blockedClients.add(client);
      };

      await engine.setDemoMode(false, seedIfEmpty: false);
      engine.localAiServer.backgroundWaitTimeout =
          const Duration(milliseconds: 100);
      engine.setAppInBackground(true);

      Future<int> postWithAgent(String path, Map<String, dynamic> body) async {
        final client = HttpClient();
        try {
          final req = await client.postUrl(
            Uri.parse('http://127.0.0.1:$port$path'),
          );
          req.headers.contentType =
              ContentType('application', 'json', charset: 'utf-8');
          req.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer ${engine.localAiServer.apiToken}',
          );
          req.headers.set('X-PAIOS-Client', 'PAIOS Web UI');
          req.write(jsonEncode(body));
          final res = await req.close();
          await utf8.decoder.bind(res).join();
          return res.statusCode;
        } finally {
          client.close(force: true);
        }
      }

      try {
        final chatStatus = await postWithAgent(
          '/v1/chat/completions',
          <String, dynamic>{
            'model': 'paios-local',
            'stream': false,
            'messages': <Map<String, String>>[
              <String, String>{'role': 'user', 'content': 'Wake test'},
            ],
          },
        );
        expect(chatStatus, HttpStatus.serviceUnavailable);

        final compStatus = await postWithAgent(
          '/v1/completions',
          <String, dynamic>{
            'model': 'paios-local',
            'stream': false,
            'prompt': 'Wake test',
          },
        );
        expect(compStatus, HttpStatus.serviceUnavailable);

        expect(blockedClients, <String>['PAIOS Web UI', 'PAIOS Web UI']);
      } finally {
        engine.localAiServer.backgroundWaitTimeout =
            const Duration(seconds: 60);
        engine.setAppInBackground(false);
        await engine.setDemoMode(true, seedIfEmpty: false);
      }
    });

    test('GET /paios/v1/config reflects downsampleImages (true and false) and toggling broadcasts config_changed', () async {
      final port = engine.localServerPort;
      final originalDownsample = engine.downsampleImages;
      final client = HttpClient();
      StreamSubscription<String>? sub;

      try {
        final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/paios/v1/events'),
        );
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${engine.localAiServer.apiToken}',
        );
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);

        final buffer = StringBuffer();
        final connectedCompleter = Completer<void>();
        final downsampleEventCompleter = Completer<void>();

        sub = utf8.decoder.bind(res).listen((chunk) {
          buffer.write(chunk);
          final text = buffer.toString();
          if (!connectedCompleter.isCompleted &&
              text.contains('event: connected\ndata: {"ok":true}\n\n')) {
            connectedCompleter.complete();
          }
          if (!downsampleEventCompleter.isCompleted &&
              text.contains(
                'event: config_changed\ndata: {"reason":"downsample_images"}\n\n',
              )) {
            downsampleEventCompleter.complete();
          }
        });

        await connectedCompleter.future.timeout(const Duration(seconds: 5));

        engine.downsampleImages = true;
        final trueRes = await _httpGetJson(
          Uri.parse('http://127.0.0.1:$port/paios/v1/config'),
          headers: authHeaders(),
        );
        expect(trueRes.statusCode, HttpStatus.ok);
        expect(trueRes.json['downsampleImages'], isTrue);

        engine.downsampleImages = false;
        await downsampleEventCompleter.future.timeout(
          const Duration(seconds: 5),
        );
        final falseRes = await _httpGetJson(
          Uri.parse('http://127.0.0.1:$port/paios/v1/config'),
          headers: authHeaders(),
        );
        expect(falseRes.statusCode, HttpStatus.ok);
        expect(falseRes.json['downsampleImages'], isFalse);
      } finally {
        await sub?.cancel();
        client.close(force: true);
        engine.downsampleImages = originalDownsample;
      }
    });

    test('Background hold queue waits for foreground resume, triggers onBackgroundInferenceBlocked, and succeeds with HTTP 200', () async {
      final port = engine.localServerPort;
      final blockedClients = <String>[];
      final blockedCompleter = Completer<void>();
      engine.onBackgroundInferenceBlocked = (client) {
        blockedClients.add(client);
        if (!blockedCompleter.isCompleted) {
          blockedCompleter.complete();
        }
      };

      await engine.setDemoMode(false, seedIfEmpty: false);
      engine.localAiServer.backgroundWaitTimeout = const Duration(seconds: 5);
      engine.setAppInBackground(true);

      try {
        final responseFuture = _httpPostJson(
          Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
          <String, dynamic>{
            'model': 'paios-local',
            'stream': false,
            'messages': <Map<String, String>>[
              <String, String>{
                'role': 'user',
                'content': 'Resume from background test',
              },
            ],
          },
          headers: authHeaders(),
        );

        await blockedCompleter.future.timeout(const Duration(seconds: 5));
        expect(blockedClients, hasLength(1));

        await Future<void>.delayed(const Duration(milliseconds: 100));
        await engine.setDemoMode(true, seedIfEmpty: false);
        engine.setAppInBackground(false);

        final res = await responseFuture.timeout(const Duration(seconds: 10));
        expect(res.statusCode, HttpStatus.ok);
        expect(res.json['object'], 'chat.completion');
        final choices = res.json['choices'] as List<dynamic>;
        expect(choices, isNotEmpty);
      } finally {
        engine.localAiServer.backgroundWaitTimeout =
            const Duration(seconds: 60);
        engine.setAppInBackground(false);
        await engine.setDemoMode(true, seedIfEmpty: false);
      }
    });

    test('Background hold queue returns HTTP 503 aicore_background_blocked after backgroundWaitTimeout expires', () async {
      final port = engine.localServerPort;
      await engine.setDemoMode(false, seedIfEmpty: false);
      engine.localAiServer.backgroundWaitTimeout =
          const Duration(milliseconds: 200);
      engine.setAppInBackground(true);

      try {
        final sw = Stopwatch()..start();
        final res = await _httpPostJson(
          Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
          <String, dynamic>{
            'model': 'paios-local',
            'stream': false,
            'messages': <Map<String, String>>[
              <String, String>{
                'role': 'user',
                'content': 'Background timeout test',
              },
            ],
          },
          headers: authHeaders(),
        );
        sw.stop();

        expect(res.statusCode, HttpStatus.serviceUnavailable);
        expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(150));
        final err = res.json['error'] as Map<String, dynamic>?;
        expect(err?['code'], 'aicore_background_blocked');
      } finally {
        engine.localAiServer.backgroundWaitTimeout =
            const Duration(seconds: 60);
        engine.setAppInBackground(false);
        await engine.setDemoMode(true, seedIfEmpty: false);
      }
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
