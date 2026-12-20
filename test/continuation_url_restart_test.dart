import 'package:flutter_test/flutter_test.dart';
import 'package:geminilocal/engine.dart';

void main() {
  group('Complete trailing URL cutoff handling', () {
    test(
      'isLikelyMidClauseCutoff returns false for a bulleted list ending in a complete URL',
      () {
        const promptBitesList =
            'PromptQuorum offers several content hubs:\n\n'
            '* **Prompt Engineering:** Guides for crafting better prompts. https://promptquorum.com/hub/prompt-engineering\n'
            '* **Local LLMs:** Resources for running open-source models locally. https://promptquorum.com/hub/local-llms\n'
            '* **Power Local LLM:** Hardware tuning and advanced guides. https://promptquorum.com/hub/power-local-llm\n'
            '* **Prompt Bites:** Short, practical prompting tips at https://promptquorum.com/hub/prompt-bites';

        expect(AIEngine.isLikelyMidClauseCutoff(promptBitesList), isFalse);
        expect(
          AIEngine.isLikelyMidClauseCutoff(
            '- **Power Local LLM:** Guide available at https://promptquorum.com/hub/power-local-llm',
          ),
          isFalse,
        );
        expect(
          AIEngine.isLikelyMidClauseCutoff(
            'API endpoint: http://localhost:8080/api/v1',
          ),
          isFalse,
        );
      },
    );

    test(
      'isLikelyMidClauseCutoff still returns true for unclosed Markdown/paren URLs and mid-clause cutoffs',
      () {
        expect(
          AIEngine.isLikelyMidClauseCutoff('Download: [https://lmstudio.ai/"'),
          isTrue,
        );
        expect(
          AIEngine.isLikelyMidClauseCutoff('Visit [Site](https://example.com'),
          isTrue,
        );
        expect(
          AIEngine.isLikelyMidClauseCutoff('See (https://example.com/guide'),
          isTrue,
        );
        expect(
          AIEngine.isLikelyMidClauseCutoff('Check https://example.com:'),
          isTrue,
        );
        expect(
          AIEngine.isLikelyMidClauseCutoff('Check https://example.com,'),
          isTrue,
        );
        expect(
          AIEngine.isLikelyMidClauseCutoff(
            'PromptQuorum provides guides for running models on',
          ),
          isTrue,
        );
      },
    );
  });

  group('Whole-list continuation restart trimming', () {
    test(
      'trims 3x PromptQuorum hub list restarts across intro paragraphs back to the first complete list',
      () {
        const firstCompleteList =
            'PromptQuorum offers several content hubs:\n\n'
            '* **Prompt Engineering:** Guides and frameworks for crafting effective prompts. https://promptquorum.com/hub/prompt-engineering\n'
            '* **Local LLMs:** Resources for running open-source models locally. https://promptquorum.com/hub/local-llms\n'
            '* **Power Local LLM:** Advanced tuning and hardware optimization guides. https://promptquorum.com/hub/power-local-llm\n'
            '* **Prompt Bites:** Short, practical prompting tips and patterns. https://promptquorum.com/hub/prompt-bites';

        const restartedThreeTimes =
            '$firstCompleteList\n\n'
            'The promptquorum server seems to be a hub for local AI and prompting resources:\n\n'
            '* **Prompt Engineering:** Tutorials on designing better prompts. https://promptquorum.com/hub/prompt-engineering\n'
            '* **Local LLMs:** Everything about running LLMs on your own hardware. https://promptquorum.com/hub/local-llms\n'
            '* **Power Local LLM:** Deep dives into high-performance local setups. https://promptquorum.com/hub/power-local-llm\n'
            '* **Prompt Bites:** Quick bite-sized prompting ideas. https://promptquorum.com/hub/prompt-bites\n\n'
            "Okay, I've checked PromptQuorum and here are the main hubs available:\n\n"
            '* **Prompt Engineering:** Techniques for getting stronger outputs from LLMs.\n'
            '* **Local LLMs:** Running models offline on consumer devices.\n'
            '* **Power Local LLM:** Maximizing speed and quality for local inference.\n'
            '* **Prompt Bites:** Digestible prompt engineering tips.';

        final result = AIEngine.detectAndTrimStutterLoop(restartedThreeTimes);
        expect(result.detected, isTrue);
        expect(result.text, firstCompleteList);
      },
    );

    test(
      'preserves multi-product comparison sections (Ollama, Jan, LM Studio) with Strengths, Limitations, and Best for',
      () {
        const comparison =
            'Here is a comparison of popular local LLM apps:\n\n'
            '### Ollama\n'
            '* **Strengths:** Lightweight CLI, fast setup, and broad model library.\n'
            '* **Limitations:** No built-in desktop chat UI out of the box.\n'
            '* **Best for:** Developers and automation workflows.\n\n'
            '### Jan\n'
            '* **Strengths:** Open-source desktop app with clean chat UI and local API.\n'
            '* **Limitations:** Smaller plugin ecosystem than older tools.\n'
            '* **Best for:** Privacy-first users wanting an open-source GUI.\n\n'
            '### LM Studio\n'
            '* **Strengths:** Polished desktop GUI, easy model discovery, and GPU tuning.\n'
            '* **Limitations:** Closed-source freeware license.\n'
            '* **Best for:** Users who want a turnkey desktop experience.';

        final result = AIEngine.detectAndTrimStutterLoop(comparison);
        expect(result.detected, isFalse);
        expect(result.text, comparison);
      },
    );
  });
}
