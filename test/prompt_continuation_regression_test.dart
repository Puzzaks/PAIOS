import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/parts/prompt.dart';
import 'package:m3x_mesh/m3x_mesh.dart';

void main() {
  group('Prompt.generate schemaBudget & guideline regressions', () {
    test(
      'excludes [AVAILABLE TOOLS] preamble from schemaBudget so >6 tools fit and omits double concise directive',
      () async {
        final prompt = Prompt(ghUrl: 'https://github.com/Puzzaks/PAIOS');
        final tools = List<M3xTool>.generate(
          8,
          (i) => M3xTool(
            name: 'tool_$i',
            app: i < 4 ? 'paios' : 'page.puzzak.app$i',
            description: 'Performs structured action number $i cleanly.',
            parameters: const {
              'type': 'object',
              'properties': {'query': {'type': 'string'}},
            },
          ),
        );

        // Even with a tight schemaBudget of 900 chars (where the ~550-char preamble
        // previously left room for only 2-3 tools), all 8 compact 1-line tool entries fit.
        final generated = await prompt.generate(
          'You are PAIOS, your on-device assistant, developed by Puzzak.',
          const [],
          const {'version': 'nano-v3'},
          tools: tools,
          maxToolSchemaChars: 900,
        );

        for (int i = 0; i < 8; i++) {
          expect(generated, contains('tool_$i'));
        }
        expect(generated, contains('Respond naturally, clearly, and completely.'));
        expect(
          generated,
          contains(
            'Stay truthful; say when you do not know something instead of guessing.',
          ),
        );
        expect(
          RegExp(r'\bconcise(?:ly)?\b', caseSensitive: false).hasMatch(generated),
          isFalse,
        );
      },
    );

    test(
      'preserves historical messages up to 1000 chars before bounding',
      () async {
        final prompt = Prompt(ghUrl: 'https://github.com/Puzzaks/PAIOS');
        final msg850 = List.filled(85, 'word12345').join(' ');
        final generated = await prompt.generate(
          'Help',
          [
            {
              'user': 'User',
              'time': '1700000000000',
              'message': msg850,
            },
          ],
          const {'version': 'nano-v3'},
          maxHistoryChars: 2800,
        );
        expect(generated, contains(msg850));
      },
    );
  });

  group('Prompt.generateContinuation toolsSummary & anti-self-intro regressions', () {
    test(
      'carries toolsSummary, instructs full-answer continuation without Finish the unfinished sentence, and strips default PAIOS self-intro',
      () async {
        final prompt = Prompt(ghUrl: 'https://github.com/Puzzaks/PAIOS');
        final tools = const [
          M3xTool(
            name: 'query_aicore_documentation',
            app: 'paios',
            description: 'Search docs',
            parameters: {'type': 'object', 'properties': {}},
          ),
          M3xTool(
            name: 'get_battery_status',
            app: 'paios',
            description: 'Battery status',
            parameters: {'type': 'object', 'properties': {}},
          ),
          M3xTool(
            name: 'get_alerts',
            app: 'page.puzzak.alerts',
            description: 'Air raid alerts',
            parameters: {'type': 'object', 'properties': {}},
          ),
        ];

        final summary = Prompt.buildCompactToolsSummary(tools);
        expect(summary, isNotNull);
        expect(summary, contains('paios (query_aicore_documentation, get_battery_status)'));
        expect(summary, contains('page.puzzak.alerts (get_alerts)'));

        final continuation = await prompt.generateContinuation(
          'You are PAIOS, your on-device assistant, developed by Puzzak.',
          const {'version': 'nano-v3'},
          '1. PAIOS\n2. ',
          'list all apps that you have tools available from',
          toolsSummary: summary,
        );

        expect(continuation, contains('### [AVAILABLE APPS & TOOLS]'));
        expect(continuation, contains(summary!));
        expect(
          continuation,
          contains(
            "Continue the full answer seamlessly from the exact end without repeating earlier points, adding '...', or restarting your introduction.",
          ),
        );
        expect(continuation, isNot(contains('Finish the unfinished sentence')));
        expect(continuation, isNot(contains('Persona:')));
        expect(continuation, isNot(contains('You are PAIOS')));
      },
    );

    test(
      'keeps custom user persona cleanly separated from Partial answer tail',
      () async {
        final prompt = Prompt(ghUrl: 'https://github.com/Puzzaks/PAIOS');
        final continuation = await prompt.generateContinuation(
          'Speak like a friendly robotics engineer.',
          const {'version': 'nano-v4'},
          'First sensor checks voltage. ',
          'Explain all sensors',
        );
        expect(continuation, contains('Style: Speak like a friendly robotics engineer.'));
        expect(continuation, isNot(contains('Finish the unfinished sentence')));
      },
    );
  });
}
