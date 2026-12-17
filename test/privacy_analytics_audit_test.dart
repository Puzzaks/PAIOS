import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/storage/analytics_service.dart';

void main() {
  group('Privacy & Firebase Analytics Audit', () {
    test('formatSafeToolCallLog includes tool/app metadata and zero argument values', () {
      const secretQuery = 'secret search query 12345';
      final formatted = AnalyticsService.formatSafeToolCallLog(
        turn: 1,
        toolName: 'duckduckgo_search',
        appName: 'paios',
        arguments: <String, dynamic>{
          'query': secretQuery,
          'lang': 'ja',
        },
      );

      expect(formatted, contains('duckduckgo_search'));
      expect(formatted, contains('paios'));
      expect(formatted, contains('argKeys: lang, query'));
      expect(formatted, isNot(contains(secretQuery)));
      expect(formatted, isNot(contains('ja')));
      expect(formatted, isNot(contains('with arguments:')));
    });

    test('AnalyticsService.log defaults to local-only and never forwards chat save spam remotely', () async {
      final remoteEvents = <Map<String, dynamic>>[];
      final service = AnalyticsService(
        notifyEngine: () {},
        remoteEventSink: (name, params) async {
          remoteEvents.add({'name': name, 'params': params});
        },
      )
        ..analyticsEnabled = true
        ..analyticsDone = true;

      await service.log('application', 'info', 'Saving chat. Length: 321');
      await service.log('application', 'info', 'Archived chat 1732189999999');
      await service.log(
        'mesh',
        'info',
        AnalyticsService.formatSafeToolCallLog(
          turn: 1,
          toolName: 'wikipedia_summary',
          appName: 'paios',
          arguments: const {'query': 'secret search query 12345'},
        ),
      );

      expect(service.logs, hasLength(3));
      expect(
        service.logs.map((e) => e['message'].toString()).join('\n'),
        isNot(contains('secret search query 12345')),
      );
      expect(remoteEvents, isEmpty);
    });

    test('defensive privacy & cardinality gate blocks unsafe messages even with sendRemote: true', () async {
      final remoteEvents = <Map<String, dynamic>>[];
      final service = AnalyticsService(
        notifyEngine: () {},
        remoteEventSink: (name, params) async {
          remoteEvents.add({'name': name, 'params': params});
        },
      )
        ..analyticsEnabled = true
        ..analyticsDone = true;

      await service.log(
        'mesh',
        'info',
        'Detected tool call (#1): \'duckduckgo_search\' on app: \'paios\' with arguments: {"query":"secret search query 12345"}',
        sendRemote: true,
      );
      await service.log(
        'application',
        'info',
        'Saving chat. Length: 321',
        sendRemote: true,
      );
      await service.log(
        'init',
        'info',
        'Found chats: 42',
        sendRemote: true,
      );
      await service.log(
        'application',
        'info',
        'Archived chat 1732189999999',
        sendRemote: true,
      );

      expect(remoteEvents, isEmpty);

      // Clean low-cardinality static event is still allowed when explicitly opted in.
      await service.log('model', 'info', 'Model is ready', sendRemote: true);
      expect(remoteEvents, hasLength(1));
      expect(remoteEvents.single['name'], equals('model'));
      expect(remoteEvents.single['params']['message'], equals('Model is ready'));
    });

    test('logToolCall emits only low-cardinality structural metadata', () async {
      final remoteEvents = <Map<String, dynamic>>[];
      final service = AnalyticsService(
        notifyEngine: () {},
        remoteEventSink: (name, params) async {
          remoteEvents.add({'name': name, 'params': params});
        },
      )
        ..analyticsEnabled = true
        ..analyticsDone = true;

      await service.logToolCall(
        toolName: 'duckduckgo_search',
        appName: 'paios',
        success: true,
      );

      expect(remoteEvents, hasLength(1));
      expect(remoteEvents.single['name'], equals('tool_call'));
      expect(
        remoteEvents.single['params'],
        equals(<String, Object>{
          'tool_name': 'duckduckgo_search',
          'app_name': 'paios',
          'status': 'success',
          'is_infra_error': 0,
        }),
      );
    });

    test('static source audit: lib/ never logs raw tool arguments or result payloads', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final dartFiles = libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();

      final violations = <String>[];
      final forbiddenLogLine = RegExp(
        r'\blog(?:Event)?\s*\([^\n]*(with arguments:|jsonEncode\s*\(\s*(?:effectiveArgs|args|arguments)|\$resultPayload)',
      );

      for (final file in dartFiles) {
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          // Skip the regex definition inside AnalyticsService itself.
          if (file.path.endsWith('analytics_service.dart') &&
              line.contains('with arguments:')) {
            continue;
          }
          if (forbiddenLogLine.hasMatch(line)) {
            violations.add('${file.path}:${i + 1}: ${line.trim()}');
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason: 'Found potential PII / argument value leaks in lib/:\n${violations.join('\n')}',
      );

      final analyticsSrc = File('lib/storage/analytics_service.dart').readAsStringSync();
      expect(analyticsSrc, contains('bool sendRemote = false'));
      expect(analyticsSrc, isNot(contains('bool sendRemote = true')));

      final engineSrc = File('lib/engine.dart').readAsStringSync();
      expect(
        engineSrc,
        contains('Future<void> log(String name, String type, String message, {bool sendRemote = false})'),
      );
    });
  });
}
