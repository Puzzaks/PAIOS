import 'package:flutter/material.dart';

import '../../../engine.dart';

/// Outcome action chosen by the user in the Hugging Face access-token dialog.
enum HfTokenDialogAction { save, clear }

/// Result returned by `showHfTokenDialog` carrying the chosen action and trimmed token.
class HfTokenDialogResult {
  final HfTokenDialogAction action;
  final String token;

  const HfTokenDialogResult({
    required this.action,
    this.token = '',
  });
}

/// Shows a modal dialog for entering, updating, or clearing the Hugging Face access token.
Future<HfTokenDialogResult?> showHfTokenDialog(
  BuildContext context,
  AIEngine engine, {
  String? currentToken,
}) async {
  final controller = TextEditingController(text: currentToken ?? '');
  final bool hasExisting = currentToken != null && currentToken.isNotEmpty;

  final String? action = await showDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) {
      return AlertDialog(
        title: Text(engine.dict.value('hf_token_title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              engine.dict.value('hf_token_desc'),
              style: Theme.of(dialogContext).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                hintText: engine.dict.value('hf_token_hint'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (_) => Navigator.of(dialogContext).pop('save'),
            ),
          ],
        ),
        actions: [
          if (hasExisting)
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('clear'),
              child: Text(engine.dict.value('hf_token_clear')),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(engine.dict.value('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('save'),
            child: Text(engine.dict.value('save')),
          ),
        ],
      );
    },
  );

  final String entered = controller.text.trim();
  controller.dispose();
  if (action == null) return null;

  if (action == 'clear' || (action == 'save' && entered.isEmpty)) {
    return const HfTokenDialogResult(action: HfTokenDialogAction.clear);
  }
  if (action == 'save') {
    return HfTokenDialogResult(
      action: HfTokenDialogAction.save,
      token: entered,
    );
  }
  return null;
}
