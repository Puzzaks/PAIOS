import 'package:flutter/material.dart';
import 'package:geminilocal/pages/settings/prompt_editor.dart';
import 'package:geminilocal/pages/settings/prompt_viewer.dart';
import 'package:geminilocal/storage/file_access_service.dart';
import 'package:provider/provider.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import '../../engine.dart';
import '../support/elements.dart';

/// Prompt manager listing built-in and custom user prompts, default persona selection, and SAF `.md` folder binding.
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
  String? _promptDirPath;

  @override
  void initState() {
    super.initState();
    _loadPromptDirPath();
  }

  Future<void> _loadPromptDirPath() async {
    try {
      final path = await FileAccessService.getDirectoryDisplayPath();
      if (mounted) setState(() => _promptDirPath = path);
    } catch (_) {}
  }

  String _dictOrFallback(AIEngine engine, String key, String fallback) {
    final val = engine.dict.value(key);
    if (val.isEmpty ||
        val == 'Loading...' ||
        val == key ||
        val.startsWith('!!!')) {
      return fallback;
    }
    return val;
  }

  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);
    final scheme = Theme.of(context).colorScheme;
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

          // ── Prompt Storage ─────────────────────────────────
          Category.settings(
            title: _dictOrFallback(
              engine,
              "settings_prompt_storage",
              "Prompt Storage",
            ),
            context: context,
          ),
          cards.cardGroup([
            CardContents.tapIcon(
              title: _dictOrFallback(
                engine,
                "prompt_dir_title",
                "Prompt file directory",
              ),
              subtitle: _promptDirPath ??
                  _dictOrFallback(
                    engine,
                    "prompt_dir_none",
                    "Tap to choose a folder",
                  ),
              icon: Icons.folder_open_rounded,
              colorBG: scheme.primaryFixedDim,
              color: scheme.onPrimaryFixed,
              action: () async {
                final picked = await FileAccessService.pickDirectory();
                if (picked != null) {
                  if (mounted) setState(() => _promptDirPath = picked);
                  await engine.promptData.importFromDirectory();
                  engine.notify();
                }
              },
            ),
          ]),
          text.info(
            title: engine.dict.value("prompt_dir_desc"),
            context: context,
            subtitle: "",
            action: () {},
          ),
        ],
      );
    });
  }
}
