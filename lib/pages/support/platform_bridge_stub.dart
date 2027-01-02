/// Web / non-IO conditional-import stub for `platform_bridge_io.dart` providing no-op native navigation
/// and `PaiosChatController`-only provider lookups.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';

bool get supportsNativeSettingsPages => false;

bool localFileExistsSync(String path) => false;

PaiosChatController watchChatController(BuildContext context) =>
    Provider.of<PaiosChatController>(context, listen: true);

PaiosChatController readChatController(BuildContext context) =>
    Provider.of<PaiosChatController>(context, listen: false);

PaiosChatController? maybeReadChatController(BuildContext context) {
  try {
    return Provider.of<PaiosChatController>(context, listen: false);
  } catch (_) {
    return null;
  }
}

Widget buildChatSettingsView({
  String? chatId,
  required bool embedded,
  VoidCallback? onClose,
}) =>
    const SizedBox.shrink();

Future<void> showChatSettingsSheet(
  BuildContext context, {
  String? chatId,
}) async {}

void openSettingsPage(BuildContext context) {}

void openLlamaModelSettingsPage(BuildContext context) {}

void openArchivedChatsPage(BuildContext context) {}

Future<void> openNewsPage(BuildContext context) async {}

void openLogsPage(BuildContext context) {}

Future<void> openModelSelectorModal(
  BuildContext context,
  PaiosChatController controller,
) async {}
