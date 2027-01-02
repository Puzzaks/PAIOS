import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:m3x_ui/m3x_ui.dart'
    show M3xAdaptiveContentFrame, M3xAdaptiveMasterDetail;
import '../engine.dart';
import '../services/toast_service.dart';
import 'chat.dart';
import 'settings/chat.dart';
import 'support/elements.dart';

/// Adaptive master-detail browser for archived chats with swipe-to-unarchive and split-pane preview.
class ArchivedChatsPage extends StatefulWidget {
  const ArchivedChatsPage({super.key});

  @override
  ArchivedChatsPageState createState() => ArchivedChatsPageState();
}

class ArchivedChatsPageState extends State<ArchivedChatsPage> {
  String? _selectedArchivedChatKey;

  int _chatMessageCount(dynamic chat) {
    if (chat is! Map) return 0;
    final cachedCount = chat["messageCount"];
    if (cachedCount is int) return cachedCount;
    final rawHistory = chat["history"];
    if (rawHistory is String && rawHistory.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHistory);
        if (decoded is List) return decoded.length;
      } catch (_) {}
    } else if (rawHistory is List) {
      return rawHistory.length;
    }
    return 0;
  }

  /// Opens a bottom sheet with unarchive, settings, and long-press delete actions for an archived chat.
  void _showChatOptionsSheet(
    BuildContext context,
    AIEngine engine,
    String key,
    Map chat,
  ) {
    showModalBottomSheet<void>(
      context: context,
      barrierLabel: chat["name"],
      isScrollControlled: false,
      enableDrag: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        final cards = Cards(context: sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 8,
                  ),
                  child: Text(
                    () {
                      final raw = chat["name"]?.toString();
                      if (raw == null || raw.isEmpty) {
                        return engine.dict.value("archived_chats");
                      }
                      if (raw == "Still loading") {
                        return engine.dict.value("generating_title");
                      }
                      return raw;
                    }(),
                    style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                cards.cardGroup([
                  CardContents.tap(
                    title: engine.dict.value("unarchive_chat"),
                    subtitle: engine.dict.value("unarchive_chat_desc"),
                    action: () async {
                      Navigator.pop(sheetContext);
                      await engine.chatData.unarchiveChat(key);
                      if (!mounted) return;
                      if (_selectedArchivedChatKey == key) {
                        _selectedArchivedChatKey = null;
                      }
                      await showAppToast(
                        engine.dict.value("chat_unarchived"),
                        context: this.context,
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  CardContents.tap(
                    title: engine.dict.value("chat_settings"),
                    subtitle: engine.dict.value("change_name"),
                    action: () async {
                      Navigator.pop(sheetContext);
                      if (engine.isBusy) {
                        await showAppToast(
                          engine.dict.value("still_generating"),
                          context: this.context,
                        );
                        return;
                      }
                      await engine.selectChat(key);
                      if (!mounted) return;
                      showModalBottomSheet<void>(
                        context: this.context,
                        barrierLabel: chat["name"],
                        isScrollControlled: false,
                        enableDrag: true,
                        useSafeArea: true,
                        showDragHandle: true,
                        builder: (_) => ChatSettingsPage(chatId: key),
                      );
                    },
                  ),
                  CardContents.longTap(
                    title: engine.dict.value("delete_chat"),
                    subtitle: engine.dict.value("delete_chat_desc"),
                    action: () {
                      showAppToast(
                        engine.dict.value("long_tap_delete"),
                        context: context,
                      );
                    },
                    longAction: () async {
                      Navigator.pop(sheetContext);
                      if (engine.isBusy && engine.currentChat == key) {
                        await showAppToast(
                          engine.dict.value("still_generating"),
                          context: this.context,
                        );
                        return;
                      }
                      await engine.chatData.deleteChat(key);
                      if (!mounted) return;
                      if (_selectedArchivedChatKey == key) {
                        _selectedArchivedChatKey = null;
                      }
                      await showAppToast(
                        engine.dict.value("chat_deleted"),
                        context: this.context,
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                ]),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Renders the placeholder detail pane on wide screens when no archived chat is selected.
  Widget _buildEmptyDetailPane(
    BuildContext context,
    AIEngine engine,
    bool hasArchivedChats,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final String subtitle = hasArchivedChats
        ? (engine.dict.tryValue("archived_chats_select_hint") ??
            "Select an archived chat from the list to view it.")
        : engine.dict.value("no_archived_chats");

    return Center(
      key: const ValueKey<String>('archived_chats_empty_detail_pane'),
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Icon(
                  Icons.archive_outlined,
                  size: 36,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                engine.dict.value("archived_chats"),
                style: textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                subtitle,
                style: textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Renders the archived chats list pane with dismiss-to-unarchive cards and selection state.
  Widget _buildMasterPane(
    BuildContext context,
    AIEngine engine,
    List<String> archivedChatKeys, {
    required bool isSplit,
    required String? activeSelectedKey,
    required VoidCallback openDetail,
  }) {
    final cards = Cards(context: context);

    Widget chatCard(dynamic chat, String key) {
      final bool isSelectedCard = isSplit && activeSelectedKey == key;
      return Dismissible(
        key: Key("archived_chat_$key"),
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 24),
          color: Theme.of(context).colorScheme.primaryContainer,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.unarchive_rounded,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
              const SizedBox(width: 8),
              Text(
                engine.dict.value("unarchive_chat"),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
        confirmDismiss: (direction) async {
          await engine.chatData.unarchiveChat(key);
          if (mounted) {
            if (_selectedArchivedChatKey == key) {
              setState(() => _selectedArchivedChatKey = null);
            }
            await showAppToast(
              engine.dict.value("chat_unarchived"),
              context: this.context,
            );
          }
          return true;
        },
        child: CardContents.doubleTap(
          title: (() {
            final rawName = chat["name"]?.toString();
            if (rawName == null || rawName.isEmpty) {
              return engine.dict.value("loading");
            }
            if (rawName == "Still loading") {
              return engine.dict.value("generating_title");
            }
            return rawName;
          })(),
          subtitle:
              "${engine.dict.value("updated")} ${formatTimeAgo(chat["updated"], engine.dict)}, ${engine.dict.value("messages")}: ${_chatMessageCount(chat)}",
          selected: isSelectedCard,
          action: () async {
            if (engine.isBusy && engine.currentChat != key) {
              await showAppToast(
                engine.dict.value("still_generating"),
                context: context,
              );
              return;
            }
            if (engine.currentChat != key) {
              await engine.selectChat(key);
            }
            if (!mounted) return;
            setState(() {
              _selectedArchivedChatKey = key;
            });
            openDetail();
          },
          icon: Icons.tune_rounded,
          secondAction: () {
            _showChatOptionsSheet(context, engine, key, chat);
          },
        ),
      );
    }

    return Scaffold(
      key: const ValueKey<String>('archived_chats_master_scaffold'),
      body: CustomScrollView(
        slivers: <Widget>[
          SliverAppBar.large(
            surfaceTintColor: Colors.transparent,
            leading: Padding(
              padding: const EdgeInsets.only(left: 5),
              child: IconButton(
                onPressed: () => Navigator.maybePop(context),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            ),
            title: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    engine.dict.value("archived_chats"),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 50,
                    horizontal: 10,
                  ),
                  child: Chip(
                    label: Text(
                      archivedChatKeys.length.toString(),
                    ),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    backgroundColor:
                        Theme.of(context).colorScheme.primaryContainer,
                    surfaceTintColor: Colors.transparent,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                      side: const BorderSide(color: Colors.transparent),
                    ),
                  ),
                ),
              ],
            ),
            pinned: true,
          ),
          SliverToBoxAdapter(
            child: PaiosMotionBlur(
              child: M3xAdaptiveContentFrame(
                maxWidth: 820,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (archivedChatKeys.isNotEmpty) ...[
                      Category.settings(
                        title: engine.dict.value("archived_chats"),
                        context: context,
                      ),
                      cards.cardGroup(
                        archivedChatKeys.map((key) {
                          Map chat = engine.chats[key] ??
                              {
                                "name": engine.dict.value("new_chat"),
                                "tokens": "0",
                                "history": "[]",
                                "created": DateTime.now()
                                    .millisecondsSinceEpoch
                                    .toString(),
                                "updated": DateTime.now()
                                    .millisecondsSinceEpoch
                                    .toString(),
                              };
                          return chatCard(chat, key);
                        }).toList(),
                      ),
                    ] else ...[
                      const SizedBox(height: 48),
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.archive_outlined,
                                size: 64,
                                color: Theme.of(context).colorScheme.outline,
                              ),
                              const SizedBox(height: 16),
                              Text(
                                engine.dict.value("no_archived_chats"),
                                style: Theme.of(context)
                                    .textTheme
                                    .titleMedium
                                    ?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 75),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        int getChatUpdated(dynamic key) {
          final chat = engine.chats[key];
          if (chat is Map && chat["updated"] != null) {
            final u = chat["updated"];
            if (u is int) return u;
            if (u is String) return int.tryParse(u) ?? 0;
          }
          return 0;
        }

        final archivedChatKeys = engine.chats.keys
            .where((k) => k != "testing" && k != "0")
            .where((key) {
              final chat = engine.chats[key];
              final isPinned =
                  chat is Map && (chat["pinned"] ?? false) == true;
              final isArchived =
                  chat is Map && (chat["isArchived"] ?? false) == true;
              return !isPinned && isArchived;
            })
            .map((k) => k.toString())
            .toList()
          ..sort((a, b) => getChatUpdated(b).compareTo(getChatUpdated(a)));

        final String? activeSelectedKey = (_selectedArchivedChatKey != null &&
                archivedChatKeys.contains(_selectedArchivedChatKey))
            ? _selectedArchivedChatKey
            : null;

        return Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: M3xAdaptiveMasterDetail(
            hasSelection: activeSelectedKey != null,
            detailKey: ValueKey<String>(
              activeSelectedKey ?? '__archived_empty__',
            ),
            onDetailClosed: () {
              if (!mounted) return;
              setState(() => _selectedArchivedChatKey = null);
            },
            masterBuilder: (context, isSplit, openDetail) {
              if (!isSplit) {
                return _buildMasterPane(
                  context,
                  engine,
                  archivedChatKeys,
                  isSplit: false,
                  activeSelectedKey: activeSelectedKey,
                  openDetail: openDetail,
                );
              }
              return ScaffoldMessenger(
                child: Builder(
                  builder: (masterContext) => _buildMasterPane(
                    masterContext,
                    engine,
                    archivedChatKeys,
                    isSplit: true,
                    activeSelectedKey: activeSelectedKey,
                    openDetail: openDetail,
                  ),
                ),
              );
            },
            detailBuilder: (context, isSplit, closeDetail) {
              final Widget detail = ChatPage(
                embedded: isSplit,
                onClose: () {
                  if (mounted) {
                    setState(() => _selectedArchivedChatKey = null);
                  }
                  closeDetail();
                },
              );
              return isSplit ? ScaffoldMessenger(child: detail) : detail;
            },
            emptyDetailBuilder: (context) => _buildEmptyDetailPane(
              context,
              engine,
              archivedChatKeys.isNotEmpty,
            ),
          ),
        );
      },
    );
  }
}
