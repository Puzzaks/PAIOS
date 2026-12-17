import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';

/// Displays a platform-safe toast/snackbar notification.
///
/// On Android and iOS, uses [Fluttertoast.showToast] guarded in a `try/catch`
/// with a floating Material 3 [SnackBar] fallback when [context] is mounted.
/// On desktop (Windows, macOS, Linux) and Web, skips [Fluttertoast] entirely
/// (avoiding `MissingPluginException`) and presents a floating M3 [SnackBar]
/// when [context] is available, otherwise logging safely via [debugPrint].
Future<void> showAppToast(
  String message, {
  BuildContext? context,
  Toast toastLength = Toast.LENGTH_SHORT,
}) async {
  final trimmed = message.trim();
  if (trimmed.isEmpty) return;

  final bool isMobile = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  if (isMobile) {
    try {
      await Fluttertoast.showToast(
        msg: trimmed,
        toastLength: toastLength,
        fontSize: 16.0,
      ).timeout(const Duration(seconds: 2));
      return;
    } catch (_) {
      // Fall back to SnackBar below.
    }
  }

  if (context != null && context.mounted) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(trimmed),
          behavior: SnackBarBehavior.floating,
          duration: toastLength == Toast.LENGTH_LONG
              ? const Duration(seconds: 4)
              : const Duration(seconds: 2),
        ),
      );
      return;
    }
  }

  debugPrint('[PAIOS Toast] $trimmed');
}
