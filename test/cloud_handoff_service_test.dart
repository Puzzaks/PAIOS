import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/services/cloud_handoff_service.dart';

void main() {
  group('CloudHandoffService.shouldSuggestCloudHandoff', () {
    test('returns true whenever isError is true', () {
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: '',
          isError: true,
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'Everything looks fine.',
          isError: true,
        ),
        isTrue,
      );
    });

    test('returns false for empty or whitespace text when isError is false', () {
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(aiText: ''),
        isFalse,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(aiText: '   \n\t  '),
        isFalse,
      );
    });

    test('detects knowledge cutoff, real-time, and internet limitations', () {
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'My knowledge cutoff is before that event occurred.',
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: "I don't have access to real-time weather data.",
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'I do not have live stock prices available.',
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'There is no internet connection on this device.',
        ),
        isTrue,
      );
    });

    test('detects inability, refusal, DeepWiki unindexed, and AICore errors', () {
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: "I can't browse external websites to verify that link.",
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'I am unable to search the web for the latest release notes.',
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'That request is beyond my capabilities.',
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText:
              'As an on-device language model, I cannot verify live news.',
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText:
              'I could not complete that: cannot find repo foo/bar, please try indexing it yourself.',
        ),
        isTrue,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'AICore is busy right now. Please try again shortly.',
        ),
        isTrue,
      );
    });

    test('returns false for normal helpful answers', () {
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText:
              "I'm happy to help! To configure Flutter routing, define a GoRouter and pass it to MaterialApp.router. You can check the docs for nested navigation examples.",
        ),
        isFalse,
      );
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: 'The capital of France is Paris.',
        ),
        isFalse,
      );
    });

    test('does not trigger on long helpful answers with a late caveat', () {
      final String longHelpfulBody = List<String>.filled(
        25,
        'Here is a detailed, step-by-step explanation of how Dart isolates work with message passing. ',
      ).join();
      final String responseWithLateCaveat =
          '$longHelpfulBody Note: I do not have internet access to check today\'s release notes.';

      expect(responseWithLateCaveat.length, greaterThan(900));
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: responseWithLateCaveat,
        ),
        isFalse,
      );
    });

    test('triggers on long responses that open with an inability in first 220 chars', () {
      final String filler = List<String>.filled(
        25,
        'Additional explanation about local execution constraints and alternatives. ',
      ).join();
      final String responseOpeningWithInability =
          "I'm sorry, I cannot browse the web to fetch that article. $filler";

      expect(responseOpeningWithInability.length, greaterThan(900));
      expect(
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: responseOpeningWithInability,
        ),
        isTrue,
      );
    });
  });

  group('CloudHandoffService.buildHandoffPayload', () {
    test('returns exact trimmed userPrompt when there are no prior turns or aiFailureText', () {
      expect(
        CloudHandoffService.buildHandoffPayload(
          userPrompt: '  What is the latest Flutter release?  ',
        ),
        'What is the latest Flutter release?',
      );
      expect(
        CloudHandoffService.buildHandoffPayload(
          userPrompt: '  What is the latest Flutter release?  ',
          aiFailureText: '   ',
        ),
        'What is the latest Flutter release?',
      );
      expect(
        CloudHandoffService.buildHandoffPayload(
          userPrompt: '  What is the latest Flutter release?  ',
          aiFailureText: '{"tool":"search","args":{"q":"flutter"}}',
        ),
        'What is the latest Flutter release?',
      );
    });

    test('returns exact trimmed userPrompt when prior turns only have System/tool JSON', () {
      final String payload = CloudHandoffService.buildHandoffPayload(
        userPrompt: 'Summarize this.',
        priorTurns: <Map<String, dynamic>>[
          {'user': 'System', 'message': 'You are a helpful assistant.'},
          {'user': 'Gemini', 'message': '{"tool":"search","args":{"q":"x"}}'},
          {'user': 'User', 'message': '   '},
        ],
      );

      expect(payload, 'Summarize this.');
    });

    test('Turn 1 with aiFailureText includes escalation header, question, and on-device reply', () {
      final String payload = CloudHandoffService.buildHandoffPayload(
        userPrompt: '  What is the weather in Tokyo right now?  ',
        aiFailureText: "  I don't have access to real-time weather data.  ",
      );

      expect(
        payload,
        'Escalated from PAIOS (on-device Gemini Nano).\n\n'
        'Question:\n'
        'What is the weather in Tokyo right now?\n\n'
        'On-device reply:\n'
        "I don't have access to real-time weather data.\n\n"
        'Please provide a complete, accurate answer.',
      );
      expect(payload, isNot(contains('Context from previous turns:')));
    });

    test('Turn 1 with long aiFailureText truncates excerpt cleanly to max 350 chars with ellipsis', () {
      final String longFailure = 'Error detail: ${'X' * 500}';
      final String payload = CloudHandoffService.buildHandoffPayload(
        userPrompt: 'Explain this error.',
        aiFailureText: longFailure,
      );

      expect(payload, startsWith('Escalated from PAIOS (on-device Gemini Nano).'));
      expect(payload, contains('Question:\nExplain this error.'));
      expect(payload, contains('On-device reply:\n'));
      expect(payload, endsWith('\n\nPlease provide a complete, accurate answer.'));

      const String marker = 'On-device reply:\n';
      const String footer = '\n\nPlease provide a complete, accurate answer.';
      final int start = payload.indexOf(marker) + marker.length;
      final int end = payload.indexOf(footer);
      final String excerpt = payload.substring(start, end);

      expect(excerpt.endsWith('…'), isTrue);
      expect(excerpt.length, lessThanOrEqualTo(350));
      expect(excerpt.length, greaterThanOrEqualTo(340));
    });

    test('includes compact context from up to last 4 User/Gemini turns and skips System', () {
      final String payload = CloudHandoffService.buildHandoffPayload(
        userPrompt: 'Compare both options.',
        priorTurns: <Map<String, dynamic>>[
          {'user': 'System', 'message': 'System prompt hidden'},
          {'user': 'User', 'message': 'Turn 1'},
          {'user': 'Gemini', 'message': 'Reply 1'},
          {'user': 'User', 'message': 'Turn 2'},
          {'user': 'Gemini', 'message': 'Reply 2'},
          {'sender': 'User', 'text': 'Turn 3'},
          {'sender': 'Gemini', 'text': 'Reply 3'},
        ],
      );

      expect(payload, startsWith('Escalated from PAIOS (on-device Gemini Nano).'));
      expect(payload, contains('Context from previous turns:'));
      expect(payload, isNot(contains('System prompt hidden')));
      expect(payload, isNot(contains('Turn 1')));
      expect(payload, isNot(contains('Reply 1')));
      expect(payload, contains('User: Turn 2'));
      expect(payload, contains('Assistant: Reply 2'));
      expect(payload, contains('User: Turn 3'));
      expect(payload, contains('Assistant: Reply 3'));
      expect(payload, endsWith('\n\nQuestion:\nCompare both options.'));
    });

    test('multi-turn with priorTurns and aiFailureText includes context, question, and on-device reply', () {
      final String longMsg = 'B' * 500;
      final String payload = CloudHandoffService.buildHandoffPayload(
        userPrompt: 'What changed in the latest version?',
        priorTurns: <Map<String, dynamic>>[
          {'user': 'System', 'message': 'Internal system instruction'},
          {'user': 'Gemini', 'message': '{"tool":"lookup","id":42}'},
          {'user': 'User', 'message': longMsg},
          {'user': 'Gemini', 'message': longMsg},
          {'sender': 'User', 'text': 'Check release notes'},
          {'sender': 'Assistant', 'text': 'Sure, which package?'},
        ],
        aiFailureText: 'My knowledge cutoff prevents me from seeing the latest release.',
      );

      expect(payload, startsWith('Escalated from PAIOS (on-device Gemini Nano).\n\nContext from previous turns:\n'));
      expect(payload, isNot(contains('Internal system instruction')));
      expect(payload, isNot(contains('"tool":"lookup"')));
      expect(payload, contains('User: Check release notes'));
      expect(payload, contains('Assistant: Sure, which package?'));
      expect(payload, contains('\n\nQuestion:\nWhat changed in the latest version?\n\n'));
      expect(
        payload,
        endsWith(
          'On-device reply:\n'
          'My knowledge cutoff prevents me from seeing the latest release.\n\n'
          'Please provide a complete, accurate answer.',
        ),
      );

      const String contextHeader = 'Escalated from PAIOS (on-device Gemini Nano).\n\nContext from previous turns:\n';
      const String questionMarker = '\n\nQuestion:\n';
      final String contextBody = payload.substring(
        contextHeader.length,
        payload.indexOf(questionMarker),
      );
      expect(contextBody.length, lessThanOrEqualTo(900));
    });

    test('caps total context length cleanly around 900 chars', () {
      final String longMsg = 'A' * 500;
      final String payload = CloudHandoffService.buildHandoffPayload(
        userPrompt: 'Final question?',
        priorTurns: <Map<String, dynamic>>[
          {'user': 'User', 'message': longMsg},
          {'user': 'Gemini', 'message': longMsg},
          {'user': 'User', 'message': longMsg},
          {'user': 'Gemini', 'message': longMsg},
        ],
      );

      const String header =
          'Escalated from PAIOS (on-device Gemini Nano).\n\nContext from previous turns:\n';
      const String footer = '\n\nQuestion:\nFinal question?';
      expect(payload.startsWith(header), isTrue);
      expect(payload.endsWith(footer), isTrue);

      final String contextBody = payload.substring(
        header.length,
        payload.length - footer.length,
      );
      expect(contextBody.length, lessThanOrEqualTo(900));
    });
  });
}
