import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/utils/think_tag_parser.dart';

void main() {
  group('splitThinkTags', () {
    test('returns empty record for empty input', () {
      expect(splitThinkTags(''), (thought: '', answer: ''));
    });

    test('preserves plain text without think tags', () {
      expect(
        splitThinkTags('  Hello, world! 1 < 2  '),
        (thought: '', answer: '  Hello, world! 1 < 2  '),
      );
    });

    test('splits standard <think>...</think> and <thought>...</thought>', () {
      expect(
        splitThinkTags('<think>\nLet me reason.\n</think>\n\nFinal answer.'),
        (thought: 'Let me reason.\n', answer: 'Final answer.'),
      );

      expect(
        splitThinkTags('<THOUGHT>Step 1</THOUGHT>  Done'),
        (thought: 'Step 1', answer: 'Done'),
      );
    });

    test('handles unclosed <think> tag', () {
      expect(
        splitThinkTags('<think>Still thinking about it'),
        (thought: 'Still thinking about it', answer: ''),
      );

      expect(
        splitThinkTags('Prefix <think>Ongoing', isFinal: false),
        (thought: 'Ongoing', answer: 'Prefix '),
      );
    });

    test('handles Gemma 4 <|channel>thought...<channel|> tags', () {
      expect(
        splitThinkTags(
          '<|channel>thought\nChecking facts.<channel|>\nThe sky is blue.',
        ),
        (thought: 'Checking facts.', answer: 'The sky is blue.'),
      );

      expect(
        splitThinkTags('<|channel>thought\nPartial reasoning', isFinal: false),
        (thought: 'Partial reasoning', answer: ''),
      );
    });

    test('handles mixed text with multiple think blocks', () {
      expect(
        splitThinkTags(
          'Intro <think>A</think> middle <thought>B</thought> outro',
        ),
        (thought: 'AB', answer: 'Intro  middle  outro'),
      );
    });

    test('holds back partial tags while streaming (isFinal: false)', () {
      expect(
        splitThinkTags('Hello <thi', isFinal: false),
        (thought: '', answer: 'Hello '),
      );
      expect(
        splitThinkTags('Hello <|channel>', isFinal: false),
        (thought: '', answer: 'Hello '),
      );
      expect(
        splitThinkTags('<think>Reasoning </thi', isFinal: false),
        (thought: 'Reasoning ', answer: ''),
      );
      expect(
        splitThinkTags('<|channel>thought\nReasoning <chan', isFinal: false),
        (thought: 'Reasoning ', answer: ''),
      );
      expect(
        splitThinkTags('Hello <end_of_', isFinal: false),
        (thought: '', answer: 'Hello '),
      );
    });

    test('strips leaked control tokens inside and outside think blocks', () {
      expect(
        splitThinkTags(
          '<think>Plan<|turn> step<turn|></think>Answer<end_of_turn><|im_end|><|eot_id|>',
        ),
        (thought: 'Plan step', answer: 'Answer'),
      );
    });
  });

  group('stripLeakedControlTokens', () {
    test('returns empty string for empty input', () {
      expect(stripLeakedControlTokens(''), '');
    });

    test('strips all known leaked control tokens case-insensitively', () {
      const input =
          'Hello<end_of_turn> <|im_end|><|EOT_ID|><|turn>world<turn|>'
          '<|channel><channel|><untrusted tool output>!</untrusted tool output>';
      expect(stripLeakedControlTokens(input), 'Hello world!');
    });

    test('preserves normal angle brackets and text', () {
      expect(
        stripLeakedControlTokens('if (a < b && c > d) return <div>ok</div>;'),
        'if (a < b && c > d) return <div>ok</div>;',
      );
    });

    test('holds back partial control token when isFinal is false', () {
      expect(
        stripLeakedControlTokens('Done<end_of_', isFinal: false),
        'Done',
      );
      expect(
        stripLeakedControlTokens('Done<end_of_', isFinal: true),
        'Done<end_of_',
      );
    });
  });
}
