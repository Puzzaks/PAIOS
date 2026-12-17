import 'package:flutter/material.dart';
import 'package:geminilocal/pages/settings/prompt_editor.dart';
import 'package:provider/provider.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import '../../engine.dart';
import '../support/elements.dart';
import 'package:geminilocal/pages/settings/prompt_viewer.dart';

class PromptsPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const PromptsPage({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  PromptsPageState createState() => PromptsPageState();
}

class PromptsPageState extends State<PromptsPage> {
  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);
    return Consumer<AIEngine>(builder: (context, engine, child) {
      final String activeId = engine.config.defaultPromptId;

      return SliverPageScaffold(
        title: engine.dict.value("prompt_manager_title"),
        embedded: widget.embedded,
        showBackButton:
            widget.embedded ? false : (widget.onBack != null ? true : null),
        onBack: widget.onBack,
        bottomSpacing: 85,
        floatingActionButton: FloatingActionButton.extended(
          icon: const Icon(Icons.add_rounded),
          label: Text(engine.dict.value("create_prompt_custom")),
          onPressed: () {
            final String customId =
                "user_${DateTime.now().millisecondsSinceEpoch}";
            engine.promptData.addUserPrompt(
              customId,
              engine.dict.value("new_prompt_name"),
              "",
              "User",
            );
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => PromptEditorPage(promptId: customId),
                settings: const RouteSettings(name: 'PromptEditorPage'),
              ),
            );
          },
        ),
        children: [
          // ── Default / system prompts ───────────────────────
          Category.settings(
            title: engine.dict.value("default_prompts_title"),
            context: context,
          ),
          cards.cardGroup([
            ...engine.promptData.defaultPrompts.keys.map((key) {
              final Map prompt = engine.promptData.defaultPrompts[key];
              final bool isSelected = (key == activeId);
              return CardContents.doubleTap(
                title: engine.promptData.getPromptDisplayName(key, engine.dict),
                subtitle: engine.dict
                    .value("by_author")
                    .replaceAll("%author%", prompt["author"] ?? "Google"),
                selected: isSelected,
                action: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => PromptViewerPage(promptId: key),
                      settings: const RouteSettings(name: 'PromptViewerPage'),
                    ),
                  );
                },
                icon: isSelected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                secondAction: () {
                  setState(() {
                    engine.config.defaultPromptId = key;
                  });
                  engine.saveSettings();
                },
              );
            }),
          ]),

          // ── User prompts ───────────────────────────────────
          Category.settings(
            title: engine.dict.value("user_prompts_title"),
            context: context,
          ),
          cards.cardGroup([
            ...engine.promptData.userPrompts.keys.map((key) {
              final bool isSelected = (key == activeId);
              return CardContents.doubleTap(
                title: engine.promptData.getPromptDisplayName(key, engine.dict),
                subtitle: "",
                selected: isSelected,
                action: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => PromptViewerPage(promptId: key),
                      settings: const RouteSettings(name: 'PromptViewerPage'),
                    ),
                  );
                },
                icon: isSelected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                secondAction: () {
                  setState(() {
                    engine.config.defaultPromptId = key;
                  });
                  engine.saveSettings();
                },
              );
            }),
            if (engine.promptData.userPrompts.isEmpty)
              CardContents.tap(
                title: engine.dict.value("no_user_prompts"),
                subtitle: engine.dict.value("no_user_prompts_desc"),
                action: () {
                  final String customId =
                      "user_${DateTime.now().millisecondsSinceEpoch}";
                  engine.promptData.addUserPrompt(
                    customId,
                    engine.dict.value("new_prompt_name"),
                    "",
                    "User",
                  );
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => PromptEditorPage(promptId: customId),
                      settings: const RouteSettings(name: 'PromptEditorPage'),
                    ),
                  );
                },
              ),
          ]),
          text.infoShort(
            title: engine.dict.value("prompt_manager_info"),
            subtitle: "",
            action: () {},
            context: context,
          ),
        ],
      );
    });
  }
}
