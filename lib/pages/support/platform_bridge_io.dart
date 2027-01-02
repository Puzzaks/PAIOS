import 'dart:io';

import 'package:flutter/material.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xWindowSizeClass;
import 'package:provider/provider.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/pages/archived_chats.dart';
import 'package:geminilocal/pages/news.dart';
import 'package:geminilocal/pages/settings.dart';
import 'package:geminilocal/pages/settings/chat.dart';
import 'package:geminilocal/pages/settings/logs.dart';
import 'package:geminilocal/pages/settings/model_llama.dart';
import 'package:geminilocal/pages/support/model_selector_dialog.dart';

bool get supportsNativeSettingsPages => true;

bool localFileExistsSync(String path) {
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

PaiosChatController watchChatController(BuildContext context) {
  try {
    return Provider.of<PaiosChatController>(context, listen: true);
  } on ProviderNotFoundException {
    return Provider.of<AIEngine>(context, listen: true);
  }
}

PaiosChatController readChatController(BuildContext context) {
  try {
    return Provider.of<PaiosChatController>(context, listen: false);
  } on ProviderNotFoundException {
    return Provider.of<AIEngine>(context, listen: false);
  }
}

PaiosChatController? maybeReadChatController(BuildContext context) {
  try {
    return Provider.of<PaiosChatController>(context, listen: false);
  } on ProviderNotFoundException {
    try {
      return Provider.of<AIEngine>(context, listen: false);
    } catch (_) {
      return null;
    }
  } catch (_) {
    return null;
  }
}

Widget buildChatSettingsView({
  String? chatId,
  required bool embedded,
  VoidCallback? onClose,
}) {
  return ChatSettingsPage(
    chatId: chatId,
    embedded: embedded,
    onClose: onClose,
  );
}

Future<void> showChatSettingsSheet(
  BuildContext context, {
  String? chatId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (BuildContext _) {
      return FractionallySizedBox(
        heightFactor: 0.85,
        child: ChatSettingsPage(chatId: chatId),
      );
    },
  );
}

void openSettingsPage(BuildContext context) {
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (BuildContext _) => const SettingsPage(),
      settings: const RouteSettings(name: 'SettingsPage'),
    ),
  );
}

void openLlamaModelSettingsPage(BuildContext context) {
  final bool isSplit =
      M3xWindowSizeClass.fromWidth(MediaQuery.sizeOf(context).width).isSplit;
  if (isSplit) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (BuildContext _) => SettingsPage(
          initialSection: SettingsSection.model,
          initialDetailSubpageBuilder: (BuildContext _) =>
              const LlamaModelSettingsPage(embedded: true),
          initialDetailSubpageName: 'LlamaModelSettingsPage',
        ),
        settings: const RouteSettings(name: 'SettingsPage'),
      ),
    );
    return;
  }
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (BuildContext _) => const LlamaModelSettingsPage(),
      settings: const RouteSettings(name: 'LlamaModelSettingsPage'),
    ),
  );
}

void openArchivedChatsPage(BuildContext context) {
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (BuildContext _) => const ArchivedChatsPage(),
      settings: const RouteSettings(name: 'ArchivedChatsPage'),
    ),
  );
}

Future<void> openNewsPage(BuildContext context) {
  return Navigator.push<void>(
    context,
    MaterialPageRoute<void>(
      builder: (BuildContext _) => const NewsPage(),
      settings: const RouteSettings(name: 'NewsPage'),
    ),
  );
}

void openLogsPage(BuildContext context) {
  final bool isSplit =
      M3xWindowSizeClass.fromWidth(MediaQuery.sizeOf(context).width).isSplit;
  if (isSplit) {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (BuildContext _) => const SettingsPage(
          initialSection: SettingsSection.logs,
        ),
        settings: const RouteSettings(name: 'SettingsPage'),
      ),
    );
    return;
  }
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (BuildContext _) => const LogsPage(),
      settings: const RouteSettings(name: 'LogsPage'),
    ),
  );
}

Future<void> openModelSelectorModal(
  BuildContext context,
  PaiosChatController controller,
) async {
  if (controller is AIEngine) {
    await showModelSelectorDialog(
      context,
      controller,
      showModelSettingsLink: true,
    );
  }
}
