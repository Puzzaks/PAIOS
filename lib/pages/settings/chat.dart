import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import '../../engine.dart';
import '../../services/toast_service.dart';
import '../settings.dart';
import '../support/elements.dart';

typedef ChatSettings = ChatSettingsPage;

/// Per-chat configuration view (rename, regenerate title, prompt override, export, pin, archive, delete).
///
/// Supports both modal bottom-sheet and split-pane (`embedded`) modes, and allows editing inactive
/// chats even while another chat is actively generating.
class ChatSettingsPage extends StatefulWidget {
  final String? chatId;
  final bool embedded;
  final VoidCallback? onClose;

  const ChatSettingsPage({
    super.key,
    this.chatId,
    this.embedded = false,
    this.onClose,
  });

  @override
  ChatSettingsPageState createState() => ChatSettingsPageState();
}

class ChatSettingsPageState extends State<ChatSettingsPage> {
  List recentTitles = [];
  bool _isRegeneratingTitle = false;

  @override
  void initState() {
    super.initState();
  }

  void _closeSettings(BuildContext context) {
    if (widget.embedded) {
      widget.onClose?.call();
    } else {
      Navigator.pop(context);
    }
  }

  bool _isEngineBusy(AIEngine engine) {
    return engine.isLoading || engine.isGenerating || engine.isContinuing;
  }

  /// Returns the decoded message history for `chatId` (live `engine.context` if active, or Hive-persisted JSON).
  List<dynamic> _historyForChat(AIEngine engine, String chatId) {
    if (chatId == engine.currentChat) {
      return engine.context;
    }
    final rawChat = engine.chats[chatId];
    if (rawChat is! Map) return const <dynamic>[];
    final rawHistory = rawChat['history'];
    if (rawHistory is String && rawHistory.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHistory);
        if (decoded is List) return decoded;
      } catch (_) {}
    } else if (rawHistory is List) {
      return rawHistory;
    }
    return const <dynamic>[];
  }

  /// Formats `chatId`'s non-system messages into a plain-text transcript for clipboard/share export.
  String _formatConversationForChat(AIEngine engine, String chatId) {
    if (chatId == engine.currentChat) {
      return engine.formatConversationForExport().trim();
    }
    final List<String> blocks = <String>[];
    for (final entry in _historyForChat(engine, chatId)) {
      if (entry is! Map) continue;
      final role = entry['user']?.toString().trim() ?? '';
      final message = entry['message']?.toString().trim() ?? '';
      if (message.isEmpty) continue;
      if (role.toLowerCase() == 'system') continue;
      final String label = switch (role) {
        'User' => 'User',
        'Gemini' => 'PAIOS',
        _ => role.isNotEmpty ? role : 'PAIOS',
      };
      blocks.add('$label:\n$message');
    }
    return blocks.join('\n\n').trim();
  }

  @override
  Widget build(BuildContext context) {
    final Widget content = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        Cards cards = Cards(context: context);
        return Consumer<AIEngine>(builder: (context, engine, child) {
          final String activeChatId = widget.chatId ?? engine.currentChat;
          final bool isCurrentChat = activeChatId == engine.currentChat;
          final bool hasConversationHistory = isCurrentChat
              ? engine.context.isNotEmpty
              : _historyForChat(engine, activeChatId).isNotEmpty;
          final ColorScheme scheme = Theme.of(context).colorScheme;
          return Scaffold(
            key: widget.embedded
                ? const ValueKey<String>('embedded_chat_settings_scaffold')
                : null,
            backgroundColor:
                widget.embedded ? scheme.surfaceContainerLowest : null,
            appBar: AppBar(
              scrolledUnderElevation: 0,
              surfaceTintColor: Colors.transparent,
              backgroundColor: widget.embedded
                  ? scheme.surfaceContainerLowest
                  : scheme.surface,
              automaticallyImplyLeading: false,
              leading: widget.embedded
                  ? Padding(
                      padding: const EdgeInsets.only(left: 5),
                      child: IconButton(
                        key: const ValueKey<String>('chat_settings_back_btn'),
                        tooltip:
                            MaterialLocalizations.of(context).backButtonTooltip,
                        onPressed: widget.onClose,
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                    )
                  : Container(),
              leadingWidth: widget.embedded ? null : 0,
              title: Text(engine.dict.value("chat_settings")),
            ),
            body: Builder(
              builder: (context) {
                final Widget settingsColumn = Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (activeChatId != "0")
                      Category.settings(
                        title: engine.dict.value("chat_settings"),
                        context: context,
                      ),
                    if (activeChatId != "0")
                      cards.cardGroup([
                        if (!_isRegeneratingTitle)
                          CardContents.doubleTap(
                            title: (() {
                              final raw =
                                  engine.chats[activeChatId]?["name"]?.toString();
                              if (raw == null || raw.isEmpty) {
                                return engine.dict.value("new_chat");
                              }
                              if (raw == "Still loading") {
                                return engine.dict.value("generating_title");
                              }
                              return raw;
                            })(),
                            subtitle: engine.dict.value("change_name"),
                            action: () {
                              List<Widget> cardlist = [];
                              if (recentTitles.isNotEmpty) {
                                for (int i = 0; i < recentTitles.length; i++) {
                                  cardlist.add(
                                    CardContents.halfTap(
                                      title: recentTitles[i],
                                      subtitle: "",
                                      action: () {
                                        final selectedTitle = recentTitles[i];
                                        recentTitles.removeAt(i);
                                        Navigator.of(context).pop();
                                        setState(() {
                                          engine.chats[activeChatId]?["name"] =
                                              selectedTitle;
                                        });
                                        engine.saveChats();
                                      },
                                    ),
                                  );
                                }
                              }
                              final rawNameForEdit =
                                  engine.chats[activeChatId]?["name"]?.toString();
                              engine.chatName.text = (rawNameForEdit == null ||
                                      rawNameForEdit == "Still loading")
                                  ? ""
                                  : rawNameForEdit;
                              showDialog(
                                context: context,
                                builder: (BuildContext newContext) => AlertDialog(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 0,
                                    vertical: 15,
                                  ),
                                  titlePadding: const EdgeInsets.only(
                                    top: 20,
                                    right: 20,
                                    left: 20,
                                  ),
                                  title: Text(engine.dict.value("edit_name")),
                                  content: Container(
                                    constraints: const BoxConstraints(
                                      minHeight: 0,
                                      maxHeight: 300,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 15,
                                          ),
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.center,
                                            children: [
                                              Expanded(
                                                child: TextField(
                                                  controller: engine.chatName,
                                                  autofocus: true,
                                                  keyboardType:
                                                      TextInputType.text,
                                                  decoration: InputDecoration(
                                                    labelText: engine.dict
                                                        .value("chat_name"),
                                                    border:
                                                        const OutlineInputBorder(
                                                      borderRadius:
                                                          BorderRadius.all(
                                                        Radius.circular(20),
                                                      ),
                                                      borderSide: BorderSide(
                                                        color: Colors.grey,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                  left: 15,
                                                ),
                                                child: IconButton(
                                                  onPressed: () async {
                                                    if (engine
                                                        .chatName.text.isEmpty) {
                                                      await showAppToast(
                                                        engine.dict
                                                            .value("name_wrong"),
                                                        context: context,
                                                      );
                                                    } else {
                                                      setState(() {
                                                        engine.chats[
                                                                    activeChatId]
                                                                ?["name"] =
                                                            engine.chatName.text
                                                                .trim();
                                                      });
                                                      engine.saveChats();
                                                      Navigator.of(newContext)
                                                          .pop();
                                                    }
                                                  },
                                                  icon: const Icon(
                                                    Icons.save_rounded,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (cardlist.isNotEmpty)
                                          Category.settings(
                                            title: engine.dict
                                                .value("previous_names"),
                                            context: context,
                                          ),
                                        if (cardlist.isNotEmpty)
                                          Container(
                                            constraints: const BoxConstraints(
                                              minHeight: 0,
                                              maxHeight: 194,
                                            ),
                                            child: SingleChildScrollView(
                                              child: cards.cardGroup(cardlist),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                            icon: Icons.auto_awesome_rounded,
                            secondAction: () async {
                              if (_isRegeneratingTitle) return;
                              if (_isEngineBusy(engine)) {
                                await showAppToast(
                                  engine.dict.value("still_generating"),
                                  context: context,
                                );
                                return;
                              }
                              setState(() {
                                _isRegeneratingTitle = true;
                              });
                              final prevName =
                                  engine.chats[activeChatId]?["name"]?.toString();
                              if (prevName != null &&
                                  prevName.isNotEmpty &&
                                  prevName != "Still loading" &&
                                  !recentTitles.contains(prevName)) {
                                recentTitles.add(prevName);
                              }
                              try {
                                await engine.regenerateChatTitle(activeChatId);
                              } finally {
                                if (mounted) {
                                  setState(() {
                                    _isRegeneratingTitle = false;
                                  });
                                }
                              }
                            },
                          ),
                        if (_isRegeneratingTitle)
                          CardContents.progress(
                            title: engine.dict.value("generating_title"),
                            subtitle: "",
                            subsubtitle: "",
                            progress: 0,
                          ),
                        if (activeChatId != "0")
                          CardContents.turn(
                            title: engine.dict.value("pin_chat"),
                            subtitle: engine.dict.value("pin_chat_desc"),
                            action: () {
                              final currentPinned =
                                  engine.chats[activeChatId]?["pinned"] ?? false;
                              final newPinned = !currentPinned;
                              if (newPinned &&
                                  (engine.chats[activeChatId]?["isArchived"] ??
                                      false)) {
                                engine.chats[activeChatId]?["isArchived"] = false;
                              }
                              setState(() {
                                engine.chats[activeChatId]?["pinned"] =
                                    newPinned;
                              });
                              engine.saveChats();
                            },
                            switcher: (value) {
                              if (value &&
                                  (engine.chats[activeChatId]?["isArchived"] ??
                                      false)) {
                                engine.chats[activeChatId]?["isArchived"] = false;
                              }
                              setState(() {
                                engine.chats[activeChatId]?["pinned"] = value;
                              });
                              engine.saveChats();
                            },
                            value:
                                engine.chats[activeChatId]?["pinned"] ?? false,
                          ),
                        if (activeChatId != "0") ...[
                          if (engine.chats[activeChatId]?["isArchived"] ?? false)
                            CardContents.tap(
                              title: engine.dict.value("unarchive_chat"),
                              subtitle:
                                  engine.dict.value("unarchive_chat_desc"),
                              action: () async {
                                await engine.chatData
                                    .unarchiveChat(activeChatId);
                                if (!context.mounted) return;
                                await showAppToast(
                                  engine.dict.value("chat_unarchived"),
                                  context: context,
                                );
                                if (mounted) setState(() {});
                              },
                            )
                          else
                            CardContents.tap(
                              title: engine.dict.value("archive_chat"),
                              subtitle: (engine.chats[activeChatId]?["pinned"] ??
                                      false)
                                  ? engine.dict.value("cannot_archive_pinned")
                                  : engine.dict.value("archive_chat_desc"),
                              action: () async {
                                if (engine.chats[activeChatId]?["pinned"] ??
                                    false) {
                                  await showAppToast(
                                    engine.dict.value("cannot_archive_pinned"),
                                    context: context,
                                  );
                                  return;
                                }
                                await engine.chatData.archiveChat(activeChatId);
                                if (!context.mounted) return;
                                await showAppToast(
                                  engine.dict.value("chat_archived"),
                                  context: context,
                                );
                                if (!context.mounted) return;
                                setState(() {});
                                _closeSettings(context);
                              },
                            ),
                        ],
                        if (activeChatId != "0") ...[
                          CardContents.tap(
                            title: engine.dict
                                    .tryValue("chat_copy_conversation") ??
                                "Copy conversation",
                            subtitle: "",
                            trailing: Icon(
                              Icons.copy_rounded,
                              color: scheme.onSurfaceVariant,
                            ),
                            action: () async {
                              final String exported =
                                  _formatConversationForChat(
                                engine,
                                activeChatId,
                              );
                              if (exported.isEmpty) {
                                await showAppToast(
                                  engine.dict
                                          .tryValue("chat_conversation_empty") ??
                                      "Nothing to copy yet",
                                  context: context,
                                );
                                return;
                              }
                              await Clipboard.setData(
                                ClipboardData(text: exported),
                              );
                              HapticFeedback.selectionClick();
                              if (!context.mounted) return;
                              await showAppToast(
                                engine.dict
                                        .tryValue("chat_conversation_copied") ??
                                    "Conversation copied to clipboard",
                                context: context,
                              );
                            },
                          ),
                          CardContents.tap(
                            title: engine.dict
                                    .tryValue("chat_share_conversation") ??
                                "Share conversation",
                            subtitle: "",
                            trailing: Icon(
                              Icons.share_rounded,
                              color: scheme.onSurfaceVariant,
                            ),
                            action: () async {
                              final String exported =
                                  _formatConversationForChat(
                                engine,
                                activeChatId,
                              );
                              if (exported.isEmpty) {
                                await showAppToast(
                                  engine.dict
                                          .tryValue("chat_conversation_empty") ??
                                      "Nothing to copy yet",
                                  context: context,
                                );
                                return;
                              }
                              HapticFeedback.lightImpact();
                              await SharePlus.instance
                                  .share(ShareParams(text: exported));
                            },
                          ),
                        ],
                        if (hasConversationHistory)
                          CardContents.longTap(
                            title: engine.dict.value("clear_context"),
                            subtitle: engine.dict
                                .value("context_desc")
                                .replaceAll(
                                  "%c",
                                  engine.chats[activeChatId]?["tokens"] ?? "0",
                                ),
                            action: () {
                              showAppToast(
                                engine.dict.value("long_tap_clear"),
                                context: context,
                              );
                            },
                            longAction: () async {
                              if (isCurrentChat && _isEngineBusy(engine)) {
                                await showAppToast(
                                  engine.dict.value("still_generating"),
                                  context: context,
                                );
                                return;
                              }
                              if (isCurrentChat) {
                                await engine.clearContext();
                              } else {
                                await engine.deleteChat(activeChatId);
                              }
                              if (!context.mounted) return;
                              showAppToast(
                                engine.dict.value("long_tap_cleared"),
                                context: context,
                              );
                              _closeSettings(context);
                            },
                          ),
                      ]),
                    Category.settings(
                      title: engine.dict.value("settings_ai"),
                      context: context,
                    ),
                    cards.cardGroup([
                      CardContents.tap(
                        title: engine.dict.value("chat_prompt"),
                        subtitle: engine.promptData.getPromptDisplayName(
                          engine.chats[activeChatId]?["promptId"] ??
                              engine.config.defaultPromptId,
                          engine.dict,
                        ),
                        action: () {
                          showDialog(
                            context: context,
                            builder: (BuildContext dialogContext) => AlertDialog(
                              title: Text(engine.dict.value("select_prompt")),
                              content: Container(
                                constraints:
                                    const BoxConstraints(maxHeight: 300),
                                child: SingleChildScrollView(
                                  child: cards.cardGroup([
                                    ...engine.promptData.defaultPrompts.keys
                                        .map((key) {
                                          return CardContents.halfTap(
                                            title: engine.promptData
                                                .getPromptDisplayName(
                                              key,
                                              engine.dict,
                                            ),
                                            subtitle: engine.dict
                                                .value("prompt_type_system"),
                                            action: () {
                                              setState(() {
                                                engine.chats[activeChatId] ??=
                                                    {};
                                                engine.chats[activeChatId]![
                                                    "promptId"] = key;
                                              });
                                              engine.saveChats();
                                              Navigator.pop(dialogContext);
                                            },
                                          );
                                        })
                                        .toList()
                                        .cast<Widget>(),
                                    ...engine.promptData.userPrompts.keys
                                        .map((key) {
                                          return CardContents.halfTap(
                                            title: engine.promptData
                                                .getPromptDisplayName(
                                              key,
                                              engine.dict,
                                            ),
                                            subtitle: engine.dict
                                                .value("prompt_type_user"),
                                            action: () {
                                              setState(() {
                                                engine.chats[activeChatId] ??=
                                                    {};
                                                engine.chats[activeChatId]![
                                                    "promptId"] = key;
                                              });
                                              engine.saveChats();
                                              Navigator.pop(dialogContext);
                                            },
                                          );
                                        })
                                        .toList()
                                        .cast<Widget>(),
                                  ]),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      CardContents.addretract(
                        title: engine.dict.value("temperature"),
                        subtitle:
                            (engine.chats[activeChatId]?["chatTemperature"] ??
                                    engine.temperature)
                                .toStringAsFixed(1),
                        actionAdd: () {
                          if ((engine.chats[activeChatId]?["chatTemperature"] ??
                                  engine.temperature) <
                              0.9) {
                            setState(() {
                              engine.chats[activeChatId] ??= {};
                              engine.chats[activeChatId]!["chatTemperature"] =
                                  (engine.chats[activeChatId]
                                              ?["chatTemperature"] ??
                                          engine.temperature) +
                                      0.1;
                            });
                            engine.saveChats();
                          }
                        },
                        actionRetract: () {
                          if ((engine.chats[activeChatId]?["chatTemperature"] ??
                                  engine.temperature) >
                              0.1) {
                            setState(() {
                              engine.chats[activeChatId] ??= {};
                              engine.chats[activeChatId]!["chatTemperature"] =
                                  (engine.chats[activeChatId]
                                              ?["chatTemperature"] ??
                                          engine.temperature) -
                                      0.1;
                            });
                            engine.saveChats();
                          }
                        },
                      ),
                      CardContents.turn(
                        title: engine.dict.value("add_time"),
                        subtitle: engine.dict.value("add_time_desc"),
                        action: () {
                          setState(() {
                            engine.chats[activeChatId] ??= {};
                            engine.chats[activeChatId]!["addCurrentTime"] =
                                !(engine.chats[activeChatId]
                                        ?["addCurrentTime"] ??
                                    engine.addCurrentTimeToRequests);
                          });
                          engine.saveChats();
                        },
                        switcher: (value) {
                          setState(() {
                            engine.chats[activeChatId] ??= {};
                            engine.chats[activeChatId]!["addCurrentTime"] =
                                value;
                          });
                          engine.saveChats();
                        },
                        value: engine.chats[activeChatId]?["addCurrentTime"] ??
                            engine.addCurrentTimeToRequests,
                      ),
                      CardContents.turn(
                        title: engine.dict.value("add_lang"),
                        subtitle: engine.dict.value("add_lang_desc"),
                        action: () {
                          setState(() {
                            engine.chats[activeChatId] ??= {};
                            engine.chats[activeChatId]!["shareLocale"] =
                                !(engine.chats[activeChatId]?["shareLocale"] ??
                                    engine.shareLocale);
                          });
                          engine.saveChats();
                        },
                        switcher: (value) {
                          setState(() {
                            engine.chats[activeChatId] ??= {};
                            engine.chats[activeChatId]!["shareLocale"] = value;
                          });
                          engine.saveChats();
                        },
                        value: engine.chats[activeChatId]?["shareLocale"] ??
                            engine.shareLocale,
                      ),
                    ]),
                    text.info(
                      title: engine.dict.value("chat_settings_desc"),
                      subtitle: engine.dict.value("chat_settings_subtitle"),
                      action: () {
                        final navigator = Navigator.of(context);
                        if (!widget.embedded && navigator.canPop()) {
                          navigator.pop();
                        }
                        navigator.push(
                          MaterialPageRoute(
                            builder: (context) => const SettingsPage(),
                            settings: const RouteSettings(name: 'SettingsPage'),
                          ),
                        );
                      },
                      context: context,
                    ),
                    if (widget.embedded) const SizedBox(height: 24),
                  ],
                );

                return PaiosMotionBlur(
                  child: SingleChildScrollView(
                    child: widget.embedded
                        ? M3xAdaptiveContentFrame(
                            maxWidth: 820,
                            child: settingsColumn,
                          )
                        : settingsColumn,
                  ),
                );
              },
            ),
          );
        });
      },
    );

    if (widget.embedded) {
      return content;
    }

    return PopScope(
      canPop: true,
      child: content,
    );
  }
}
