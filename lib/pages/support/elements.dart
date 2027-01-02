import 'dart:convert';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:m3x_chat/m3x_chat.dart';
import 'package:m3x_mesh/m3x_mesh.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/parts/translator.dart';
import 'package:geminilocal/services/cloud_handoff_service.dart';
import 'package:geminilocal/services/toast_service.dart';
import 'package:share_plus/share_plus.dart';
import 'platform_bridge_stub.dart'
    if (dart.library.io) 'platform_bridge_io.dart';

part 'thought_process_bubble.dart';
part 'tool_call_bubble.dart';


class Cards {
  double cardMarginV = 2;
  double cardMarginH = 15;
  Radius cardROuter = const Radius.circular(20);
  Radius cardRInner = const Radius.circular(5);
  Map<String,double> cardMargins = {"h":15, "v":2};
  late BuildContext context;

  double cardElevation = 3;

  Cards._internal(this.context);
  factory Cards({required BuildContext context}){
    return Cards._internal(context);
  }

  Color tintColor (context) {
    return Theme.of(context).colorScheme.primary;
  }

  Color cardColor (context) {
    return Theme.of(context).colorScheme.surfaceContainer;
  }

  Widget cardGroup(List<Widget> cards) {
    switch(cards.length){
      case 0: return const SizedBox.shrink();
      case 1: return Card(
        clipBehavior: Clip.hardEdge,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(cardROuter),
        ),
        surfaceTintColor: tintColor(context),
        color: cardColor(context),
        elevation: cardElevation,
        margin: EdgeInsets.symmetric(
            horizontal: cardMarginH,
            vertical: cardMarginV
        ),
        child: SizedBox(
          width: double.infinity,
          child: cards[0],
        ),
      );
      case 2: return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            clipBehavior: Clip.hardEdge,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.only(
                  bottomRight: cardRInner,
                  topRight: cardROuter,
                  topLeft: cardROuter,
                  bottomLeft: cardRInner
              ),
            ),
            surfaceTintColor: tintColor(context),
            color: cardColor(context),
            elevation: cardElevation,
            margin: EdgeInsets.symmetric(
                horizontal: cardMarginH,
                vertical: cardMarginV
            ),
            child: cards[0],
          ),
          Card(
            clipBehavior: Clip.hardEdge,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.only(
                  bottomRight: cardROuter,
                  topRight: cardRInner,
                  topLeft: cardRInner,
                  bottomLeft: cardROuter
              ),
            ),
            surfaceTintColor: tintColor(context),
            color: cardColor(context),
            elevation: cardElevation,
            margin: EdgeInsets.symmetric(
                horizontal: cardMarginH,
                vertical: cardMarginV
            ),
            child: cards[1],
          ),
        ],
      );
      default:
        List<Widget> cardsOut = [];
        cardsOut.add(
            Card(
              clipBehavior: Clip.hardEdge,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.only(
                    bottomRight: cardRInner,
                    topRight: cardROuter,
                    topLeft: cardROuter,
                    bottomLeft: cardRInner
                ),
              ),
              surfaceTintColor: tintColor(context),
              color: cardColor(context),
              elevation: cardElevation,
              margin: EdgeInsets.symmetric(
                  horizontal: cardMarginH,
                  vertical: cardMarginV
              ),
              child: cards[0],
            )
        );
        for(int i = 1; i<cards.length - 1; i++){
          cardsOut.add(
              Card(
                clipBehavior: Clip.hardEdge,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.only(
                      bottomRight: cardRInner,
                      topRight: cardRInner,
                      topLeft: cardRInner,
                      bottomLeft: cardRInner
                  ),
                ),
                surfaceTintColor: tintColor(context),
                color: cardColor(context),
                elevation: cardElevation,
                margin: EdgeInsets.symmetric(
                    horizontal: cardMarginH,
                    vertical: cardMarginV
                ),
                child: cards[i],
              )
          );
        }
        cardsOut.add(
            Card(
              clipBehavior: Clip.hardEdge,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.only(
                    bottomRight: cardROuter,
                    topRight: cardRInner,
                    topLeft: cardRInner,
                    bottomLeft: cardROuter

                ),
              ),
              surfaceTintColor: tintColor(context),
              color: cardColor(context),
              elevation: cardElevation,
              margin: EdgeInsets.symmetric(
                  horizontal: cardMarginH,
                  vertical: cardMarginV
              ),
              child: cards[cards.length - 1],
            )
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: cardsOut,
        );
    }
  }
}

class CardContents {
  static Widget tap({
    required String title,
    required String subtitle,
    required VoidCallback action,
    Widget? trailing,
    bool selected = false,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    return Builder(
      builder: (context) {
        final ColorScheme scheme = Theme.of(context).colorScheme;
        final Color? emphasisColor =
            selected ? scheme.onSecondaryContainer : null;
        final Color? subtitleColor = selected
            ? scheme.onSecondaryContainer.withValues(alpha: 0.85)
            : null;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          color: selected ? scheme.secondaryContainer : Colors.transparent,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: action,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                child: IconTheme.merge(
                  data: IconThemeData(color: emphasisColor),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (!hasSubtitle) const SizedBox(height: 10),
                            Text(
                              title,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                                color: emphasisColor,
                              ),
                            ),
                            if (hasSubtitle)
                              Text(
                                subtitle,
                                style: subtitleColor != null
                                    ? TextStyle(color: subtitleColor)
                                    : null,
                              )
                            else
                              const SizedBox(height: 10),
                          ],
                        ),
                      ),
                      if (trailing != null) ...[
                        const SizedBox(width: 12),
                        trailing,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
  static Widget halfTap({
    required String title,
    required String subtitle,
    required VoidCallback action,
    Widget? trailing,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    return InkWell(
      onTap: action,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: 20, vertical: 10
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (!hasSubtitle) const SizedBox(height: 5),
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                  ),
                  if (hasSubtitle)
                    Text(subtitle)
                  else
                    const SizedBox(height: 5),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 12),
              trailing,
            ],
          ],
        ),
      ),
    );
  }
  static Widget tapIcon({
    required String title,
    required String subtitle,
    required VoidCallback action,
    required IconData icon,
    required Color color,
    required Color colorBG,
    Widget? trailing,
    bool selected = false,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    return Builder(
      builder: (context) {
        final ColorScheme scheme = Theme.of(context).colorScheme;
        final Color? emphasisColor =
            selected ? scheme.onSecondaryContainer : null;
        final Color? subtitleColor = selected
            ? scheme.onSecondaryContainer.withValues(alpha: 0.85)
            : null;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          color: selected ? scheme.secondaryContainer : Colors.transparent,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: action,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: [
                    ClipRRect(
                      clipBehavior: Clip.hardEdge,
                      borderRadius: const BorderRadius.all(Radius.circular(35)),
                      child: Container(
                        height: 35,
                        width: 35,
                        color: colorBG,
                        child: Icon(
                          icon,
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 15),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (!hasSubtitle) const SizedBox(height: 10),
                          Text(
                            title,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 18,
                              color: emphasisColor,
                            ),
                          ),
                          if (hasSubtitle)
                            Text(
                              subtitle,
                              style: subtitleColor != null
                                  ? TextStyle(color: subtitleColor)
                                  : null,
                            )
                          else
                            const SizedBox(height: 10),
                        ],
                      ),
                    ),
                    if (trailing != null) ...[
                      const SizedBox(width: 12),
                      trailing,
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
  static Widget static({
    required String title,
    required String subtitle,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: 20, vertical: 10
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!hasSubtitle) const SizedBox(height: 10),
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                  overflow: TextOverflow.ellipsis,
                ),
                if (hasSubtitle)
                  Text(
                    subtitle,
                    overflow: TextOverflow.ellipsis,
                  )
                else
                  const SizedBox(height: 10),
              ],
            ),
          ),
        ],
      ),
    );
  }
  static Widget progress({
    required String title,
    required String subtitle,
    String subsubtitle = "",
    double? progress,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    final bool hasSubsubtitle = subsubtitle.isNotEmpty;
    return Builder(
      builder: (context) {
        final ThemeData theme = Theme.of(context);
        return Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 10,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                overflow: TextOverflow.ellipsis,
              ),
              if (hasSubtitle || hasSubsubtitle) ...[
                const SizedBox(height: 2),
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      if (hasSubtitle)
                        Text(
                          subtitle,
                          style: theme.textTheme.bodyMedium,
                        ),
                      if (hasSubsubtitle)
                        Text(
                          subsubtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              Padding(
                padding: EdgeInsets.symmetric(
                  vertical: (!hasSubtitle && !hasSubsubtitle) ? 9 : 5,
                ),
                child: LinearProgressIndicator(
                  value: (progress == null || progress < 0)
                      ? null
                      : progress.clamp(0.0, 1.0),
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
  static Widget doubleTap({
    required String title,
    required String subtitle,
    required VoidCallback action,
    required VoidCallback secondAction,
    required IconData icon,
    bool selected = false,
    String? secondActionTooltip,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    return Builder(
      builder: (context) {
        final ColorScheme scheme = Theme.of(context).colorScheme;
        final Color? emphasisColor =
            selected ? scheme.onSecondaryContainer : null;
        final Color? subtitleColor = selected
            ? scheme.onSecondaryContainer.withValues(alpha: 0.85)
            : null;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          color: selected ? scheme.secondaryContainer : Colors.transparent,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: action,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                child: IntrinsicHeight(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (!hasSubtitle) const SizedBox(height: 10),
                            Text(
                              title,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                                color: emphasisColor,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (hasSubtitle)
                              Text(
                                subtitle,
                                style: subtitleColor != null
                                    ? TextStyle(color: subtitleColor)
                                    : null,
                                overflow: TextOverflow.ellipsis,
                              )
                            else
                              const SizedBox(height: 10),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          VerticalDivider(
                            thickness: 3,
                            radius: const BorderRadius.all(Radius.circular(15)),
                            color: selected
                                ? scheme.onSecondaryContainer
                                    .withValues(alpha: 0.25)
                                : null,
                          ),
                          IconButton(
                            tooltip: secondActionTooltip ?? title,
                            icon: Icon(
                              icon,
                              size: 32,
                              color: emphasisColor,
                            ),
                            onPressed: secondAction,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
  static Widget longTap({
    required String title,
    required String subtitle,
    required VoidCallback action,
    required VoidCallback longAction,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    return InkWell(
      onTap: action,
      onLongPress: longAction,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: 20, vertical: 10
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (!hasSubtitle) const SizedBox(height: 10),
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                  ),
                  if (hasSubtitle)
                    Text(subtitle)
                  else
                    const SizedBox(height: 10),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
  static Widget turn({
    required String title,
    required String subtitle,
    required VoidCallback? action,
    required ValueChanged<bool>? switcher,
    required bool value
  }) {
    final bool isEnabled = switcher != null;
    return Builder(
      builder: (context) {
        final colorScheme = Theme.of(context).colorScheme;
        return InkWell(
          onTap: isEnabled ? action : null,
          child: Padding(
            padding: const EdgeInsets.only(
                top: 10,
                bottom: 10,
                right: 15,
                left: 20
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                          color: isEnabled
                              ? null
                              : colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                      if (subtitle.isNotEmpty)
                        Text(
                          subtitle,
                          style: isEnabled
                              ? null
                              : TextStyle(
                                  color: colorScheme.onSurfaceVariant
                                      .withValues(alpha: 0.75),
                                ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Switch(
                  value: value,
                  onChanged: switcher,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
  static Widget addretract({
    required String title,
    required String subtitle,
    required VoidCallback actionAdd,
    required VoidCallback actionRetract,
    String? retractTooltip,
    String? addTooltip,
    Dictionary? dict,
  }) {
    final String effectiveRetractTooltip = retractTooltip ??
        (dict != null && dict.value('a11y_decrease').isNotEmpty
            ? '${dict.value('a11y_decrease')} $title'
            : 'Decrease $title');
    final String effectiveAddTooltip = addTooltip ??
        (dict != null && dict.value('a11y_increase').isNotEmpty
            ? '${dict.value('a11y_increase')} $title'
            : 'Increase $title');
    return Padding(
      padding: const EdgeInsets.only(
          top: 10,
          bottom: 10,
          right: 15,
          left: 20
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                ),
                if (subtitle.isNotEmpty)
                  Text(subtitle),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: effectiveRetractTooltip,
                icon: const Icon(Icons.remove_rounded),
                onPressed: actionRetract,
              ),
              IconButton(
                tooltip: effectiveAddTooltip,
                icon: const Icon(Icons.add_rounded),
                onPressed: actionAdd,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class Category {
  static Widget settings({
    required String title,
    required BuildContext context
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 20, left: 20, right: 20, bottom: 10),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}



// ignore: camel_case_types
class text {
  static Widget info({
    required String title,
    required String subtitle,
    required VoidCallback action,
    required BuildContext context
  }) {
    return Padding(
      padding: const EdgeInsets.only(
          bottom: 50,
          left: 20,
          right: 20,
          top: 10
      ),
      child: SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                size: 24,
              ),
              const SizedBox(height: 20),
              Text(
                title,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (subtitle.isNotEmpty) const SizedBox(height: 5),
              if (subtitle.isNotEmpty)
                InkWell(
                  onTap: action,
                  child: Text(
                    subtitle,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.bold,
                        decoration: TextDecoration.underline
                    ),
                  ),
                )
            ],
          )
      ),
    );
  }
  static Widget infoShort({
    required String title,
    required String subtitle,
    required VoidCallback action,
    required BuildContext context
  }) {
    return Padding(
      padding: const EdgeInsets.only(
          bottom: 0,
          left: 20,
          right: 20,
          top: 10
      ),
      child: SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                size: 24,
              ),
              const SizedBox(height: 20),
              Text(
                title,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (subtitle.isNotEmpty) const SizedBox(height: 5),
              if (subtitle.isNotEmpty)
                InkWell(
                  onTap: action,
                  child: Text(
                    subtitle,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.bold,
                        decoration: TextDecoration.underline
                    ),
                  ),
                )
            ],
          )
      ),
    );
  }
  Widget userMessage (String text, BuildContext context, double width){
    return Padding(
      padding: EdgeInsetsGeometry.only(
          bottom: 50,
          left: 20,
          right: 20,
          top: 10
      ),
      child: SizedBox(
          width: width - 40,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                size: 24,
              ),
              const SizedBox(height: 20),
              Text(
                text,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          )
      ),
    );
  }

  static final Map<String, bool> _existingImagePathCache = <String, bool>{};

  static bool _imagePathExists(String? path, {bool useCache = true}) {
    if (path == null || path.isEmpty) return false;
    if (useCache) {
      final cached = _existingImagePathCache[path];
      if (cached != null) return cached;
    }
    bool exists = false;
    try {
      exists = localFileExistsSync(path);
    } catch (_) {
      exists = false;
    }
    if (useCache || exists) {
      if (_existingImagePathCache.length >= 256) {
        _existingImagePathCache.clear();
      }
      _existingImagePathCache[path] = exists;
    }
    return exists;
  }

  static String _dictOrDefault(Dictionary? dict, String key, String fallback) {
    if (dict == null) return fallback;
    if (!dict.dictionary.containsKey(dict.locale)) return fallback;
    final val = dict.value(key);
    if (val.isEmpty || val == '!!! $key' || val == key) {
      return fallback;
    }
    return val;
  }

  static String _senderOf(dynamic entry) {
    if (entry is Map) {
      return (entry['user'] ?? entry['sender'])?.toString() ?? '';
    }
    return '';
  }

  static MarkdownStyleSheet _buildAiMarkdownStyleSheet(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final codeStyle = (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontFamily: 'monospace',
      fontSize: 12.5,
      color: colorScheme.onSurface,
      backgroundColor: Colors.transparent,
    );
    return MarkdownStyleSheet.fromTheme(theme).copyWith(
      a: TextStyle(
        color: colorScheme.primary,
        decoration: TextDecoration.underline,
        decorationColor: colorScheme.primary,
      ),
      code: codeStyle,
      codeblockPadding: const EdgeInsets.all(10),
      codeblockDecoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      blockquotePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      blockquoteDecoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(
            color: colorScheme.primary,
            width: 3,
          ),
        ),
      ),
    );
  }

  static ({String userPrompt, List<Map<String, dynamic>> priorTurns})
      _extractTurnContextForHandoff(
    List conversation,
    int messageIndex,
    String lastUser,
  ) {
    String userPrompt = '';
    int priorLimit = -1;

    if (messageIndex >= conversation.length && lastUser.trim().isNotEmpty) {
      userPrompt = lastUser.trim();
      priorLimit = conversation.length;
      for (int idx = conversation.length - 1; idx >= 0; idx--) {
        final entry = conversation[idx];
        if (entry is! Map) continue;
        final sender = _senderOf(entry);
        if (sender == 'User') {
          final msg = entry['message']?.toString().trim() ?? '';
          if (msg == userPrompt) {
            priorLimit = idx;
          }
          break;
        }
      }
    } else {
      final int startIdx = messageIndex < conversation.length
          ? messageIndex - 1
          : conversation.length - 1;
      for (int idx = startIdx; idx >= 0; idx--) {
        final entry = conversation[idx];
        if (entry is! Map) continue;
        if (_senderOf(entry) == 'User') {
          final msg = entry['message']?.toString().trim() ?? '';
          if (msg.isNotEmpty) {
            userPrompt = msg;
            priorLimit = idx;
            break;
          }
        }
      }
    }

    if (userPrompt.isEmpty) {
      return (userPrompt: '', priorTurns: const <Map<String, dynamic>>[]);
    }

    final List<Map<String, dynamic>> reversedPrior = <Map<String, dynamic>>[];
    for (int idx = priorLimit - 1;
        idx >= 0 && reversedPrior.length < 4;
        idx--) {
      final entry = conversation[idx];
      if (entry is! Map) continue;
      final sender = _senderOf(entry);
      if (sender != 'User' && sender != 'Gemini') continue;
      final msg = entry['message']?.toString().trim() ?? '';
      if (msg.isEmpty) continue;
      if (sender == 'Gemini' && _extractToolCall(msg) != null) continue;
      reversedPrior.add(<String, dynamic>{
        'user': sender,
        'message': msg,
      });
    }

    return (
      userPrompt: userPrompt,
      priorTurns: reversedPrior.reversed.toList(),
    );
  }

  static Future<void> _triggerGeminiHandoff({
    required BuildContext context,
    required Dictionary? dict,
    required String userPrompt,
    required List<Map<String, dynamic>> priorTurns,
    String? aiFailureText,
  }) async {
    final String payload = CloudHandoffService.buildHandoffPayload(
      userPrompt: userPrompt,
      priorTurns: priorTurns,
      aiFailureText: aiFailureText,
    );
    final String outcome = await CloudHandoffService.handoffToGemini(
      payload: payload,
    );
    if (!context.mounted) return;
    await handleGeminiHandoffOutcome(
      context: context,
      dict: dict,
      outcome: outcome,
      payload: payload,
    );
  }

  static bool _readControllerBool(
    PaiosChatController? controller,
    bool Function(dynamic target) reader,
    bool fallback,
  ) {
    if (controller == null) return fallback;
    try {
      final dynamic value = reader(controller);
      if (value is bool) return value;
    } catch (_) {}
    return fallback;
  }

  static String? _formatPerfStatsLabel(Map rawLine) {
    final dynamic rawTtft = rawLine['ttftMs'] ?? rawLine['ttft_ms'];
    final dynamic rawTokPerSec =
        rawLine['tokPerSec'] ?? rawLine['tokens_per_sec'];
    final dynamic rawTokenCount =
        rawLine['tokenCount'] ?? rawLine['token_count'];

    final int? ttftMs = rawTtft is num ? rawTtft.toInt() : null;
    final double? tokPerSec =
        rawTokPerSec is num ? rawTokPerSec.toDouble() : null;
    final int? tokenCount = rawTokenCount is num ? rawTokenCount.toInt() : null;

    final List<String> parts = <String>[];
    if (ttftMs != null && ttftMs >= 0) {
      parts.add('TTFT ${(ttftMs / 1000.0).toStringAsFixed(2)}s');
    }
    if (tokPerSec != null && tokPerSec > 0) {
      parts.add('${tokPerSec.toStringAsFixed(1)} tok/s');
    }
    if (tokenCount != null && tokenCount > 0) {
      parts.add('${tokenCount}t');
    }
    if (parts.isEmpty) return null;
    return parts.join(' • ');
  }

  static final RegExp _thinkTagHintRegex = RegExp(
    r'</?(?:think|thought|reasoning)\s*>|<\|channel>\s*thought|<channel\|>|<\|(?:begin_of_thought|end_of_thought|/?thought)\|>',
    caseSensitive: false,
  );
  static final RegExp _closedThinkBlockRegex = RegExp(
    r'<(?:think|thought|reasoning)\s*>([\s\S]*?)</(?:think|thought|reasoning)\s*>|'
    r'<\|channel>\s*thought([\s\S]*?)<channel\|>|'
    r'<\|begin_of_thought\|>([\s\S]*?)<\|end_of_thought\|>|'
    r'<\|thought\|>([\s\S]*?)<\|/thought\|>',
    caseSensitive: false,
  );
  static final RegExp _openThinkTagRegex = RegExp(
    r'<(?:think|thought|reasoning)\s*>|<\|channel>\s*thought|<\|begin_of_thought\|>|<\|thought\|>',
    caseSensitive: false,
  );
  static final RegExp _closeThinkTagRegex = RegExp(
    r'</(?:think|thought|reasoning)\s*>|<channel\|>|<\|end_of_thought\|>|<\|/thought\|>',
    caseSensitive: false,
  );
  static final RegExp _leakedControlTokenRegex = RegExp(
    r'</?untrusted\s+tool\s+output>|<\|im_end\|>|<end_of_turn>|<\|eot_id\|>|<channel\|>|<\|channel>|<\|image>|<image\|>|<\|audio>|<audio\|>|<\|think\|>|<\|turn>|<turn\|>',
    caseSensitive: false,
  );
  static final RegExp _toolCallStartMarkerRegex = RegExp(
    r'```(?:json|tool_call|tool_calls)?\s*(?:\{|\[|<|$)|'
    r'<tool_calls?\b[^>]*>|'
    r'<\|tool_call\b[^>]*>|'
    r'<function_call\b[^>]*>|'
    r'<\|call[:>]',
    caseSensitive: false,
  );
  static final RegExp _toolCallJsonStartRegex = RegExp(
    r'''\{\s*["'](?:tool|name|method|function|app|tool_call|tool_calls)["']\s*:''',
  );
  static final RegExp _leakedHintLineRegex = RegExp(
    r'\[Hint:[^\]]*\]',
    caseSensitive: false,
  );

  static String _stripLeakedControlTokens(String raw) {
    if (raw.isEmpty || !raw.contains('<')) return raw;
    return raw.replaceAll(_leakedControlTokenRegex, '');
  }

  /// Extracts clean natural-language prose appearing before a tool call
  /// payload (JSON object, fenced json block, or `tool_call` /
  /// `tool_calls` block), stripping leaked `[Hint: ...]` lines and trailing
  /// control tokens.
  static String _extractToolCallPreamble(String rawMessage) {
    if (rawMessage.trim().isEmpty) return '';

    final String working = _extractRetroactiveThoughts(rawMessage).answer;
    if (working.trim().isEmpty) return '';

    int cutIndex = working.length;

    final RegExpMatch? markerMatch =
        _toolCallStartMarkerRegex.firstMatch(working);
    if (markerMatch != null && markerMatch.start < cutIndex) {
      cutIndex = markerMatch.start;
    }

    final RegExpMatch? jsonKeyMatch =
        _toolCallJsonStartRegex.firstMatch(working);
    if (jsonKeyMatch != null && jsonKeyMatch.start < cutIndex) {
      cutIndex = jsonKeyMatch.start;
    }

    final int braceOnNewline = working.indexOf(RegExp(r'(?:^|\n)\s*\{'));
    if (braceOnNewline != -1) {
      final int bracePos = working.indexOf('{', braceOnNewline);
      if (bracePos != -1 && bracePos < cutIndex) {
        cutIndex = bracePos;
      }
    }

    if (cutIndex == working.length) {
      final int firstBrace = working.indexOf('{');
      if (firstBrace != -1) {
        cutIndex = firstBrace;
      }
    }

    if (cutIndex <= 0) return '';

    String preamble = working.substring(0, cutIndex);
    preamble = _stripLeakedControlTokens(preamble);
    preamble = preamble.replaceAll(_leakedHintLineRegex, '');
    preamble = preamble.replaceAll(
      RegExp(r'(?:```[a-z_]*|<\/?[a-z_|]*)\s*$', caseSensitive: false),
      '',
    );
    preamble = preamble.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    return preamble;
  }

  /// Retroactively separates `<think>...</think>`, `<thought>...</thought>`,
  /// `<reasoning>...</reasoning>`, `<|begin_of_thought|>...<|end_of_thought|>`,
  /// `<|thought|>...<|/thought|>`, and Gemma 4 `<|channel>thought...<channel|>`
  /// blocks (including orphan closing tags or unclosed opening tags) from
  /// committed AI messages and strips stray leaked wrapper/control tokens.
  static ({String? thoughts, String answer}) _extractRetroactiveThoughts(
    String raw,
  ) {
    if (!raw.contains('<')) {
      return (thoughts: null, answer: raw);
    }
    if (!_thinkTagHintRegex.hasMatch(raw)) {
      return (thoughts: null, answer: _stripLeakedControlTokens(raw));
    }

    final List<String> thoughtParts = <String>[];

    String remaining = raw.replaceAllMapped(_closedThinkBlockRegex, (Match m) {
      final String body = _stripLeakedControlTokens(
        m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4) ?? '',
      ).trim();
      if (body.isNotEmpty) {
        thoughtParts.add(body);
      }
      return '';
    });

    final RegExpMatch? orphanClose = _closeThinkTagRegex.firstMatch(remaining);
    if (orphanClose != null) {
      final String before =
          _stripLeakedControlTokens(remaining.substring(0, orphanClose.start))
              .trim();
      if (before.isNotEmpty) {
        thoughtParts.add(before);
      }
      remaining = remaining.substring(orphanClose.end);
    }

    final RegExpMatch? unclosedOpen = _openThinkTagRegex.firstMatch(remaining);
    if (unclosedOpen != null) {
      final String after =
          _stripLeakedControlTokens(remaining.substring(unclosedOpen.end))
              .trim();
      if (after.isNotEmpty) {
        thoughtParts.add(after);
      }
      remaining = remaining.substring(0, unclosedOpen.start);
    }

    final String combinedThoughts = thoughtParts.join('\n\n').trim();
    final String cleanedAnswer = _stripLeakedControlTokens(remaining).trim();
    return (
      thoughts: combinedThoughts.isNotEmpty ? combinedThoughts : null,
      answer: cleanedAnswer,
    );
  }

  static Widget _buildAiMessageActions({
    required BuildContext context,
    required String aiText,
    required int messageIndex,
    required Dictionary? dict,
    required bool showReadAloud,
    required bool isSpeakingThis,
    required void Function(String rawText, int messageIndex)? onSpeakMessage,
    required VoidCallback? onStopSpeaking,
    required String userPrompt,
    required List<Map<String, dynamic>> priorTurns,
    bool isError = false,
    bool showSubtleHandoff = false,
    String? perfStatsLabel,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final bool hasHandoffPrompt = userPrompt.trim().isNotEmpty;
    final bool hasAiText = aiText.trim().isNotEmpty;
    final bool showProactivePill = hasHandoffPrompt &&
        CloudHandoffService.shouldSuggestCloudHandoff(
          aiText: aiText,
          isError: isError,
        );

    final List<Widget> rowButtons = <Widget>[];
    if (showReadAloud) {
      final String tooltip = isSpeakingThis
          ? _dictOrDefault(dict, 'voice_stop_speaking', 'Stop speaking')
          : _dictOrDefault(dict, 'voice_read_aloud', 'Read aloud');
      rowButtons.add(
        IconButton(
          key: ValueKey<String>('read_aloud_btn_$messageIndex'),
          icon: Icon(
            isSpeakingThis
                ? Icons.stop_circle_rounded
                : Icons.volume_up_rounded,
            size: 24,
            color: isSpeakingThis
                ? scheme.primary
                : scheme.onSurfaceVariant.withValues(alpha: 0.78),
          ),
          tooltip: tooltip,
          padding: const EdgeInsets.all(12),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.padded,
            backgroundColor: isSpeakingThis
                ? scheme.primaryContainer.withValues(alpha: 0.55)
                : Colors.transparent,
          ),
          onPressed: () {
            HapticFeedback.lightImpact();
            if (isSpeakingThis) {
              onStopSpeaking?.call();
            } else {
              onSpeakMessage?.call(aiText, messageIndex);
            }
          },
        ),
      );
    }

    if (showSubtleHandoff && hasAiText) {
      rowButtons.add(
        IconButton(
          key: ValueKey<String>('copy_response_btn_$messageIndex'),
          icon: const Icon(Icons.copy_rounded),
          iconSize: 24,
          color: scheme.onSurfaceVariant,
          tooltip: _dictOrDefault(
            dict,
            'chat_copy_response',
            'Copy response',
          ),
          padding: const EdgeInsets.all(12),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: aiText));
            HapticFeedback.selectionClick();
            if (!context.mounted) return;
            await showAppToast(
              _dictOrDefault(
                dict,
                'chat_response_copied',
                'Response copied to clipboard',
              ),
              context: context,
            );
          },
        ),
      );
      rowButtons.add(
        IconButton(
          key: ValueKey<String>('share_message_btn_$messageIndex'),
          icon: const Icon(Icons.share_rounded),
          iconSize: 24,
          color: scheme.onSurfaceVariant,
          tooltip: _dictOrDefault(
            dict,
            'chat_share_message',
            'Share message',
          ),
          padding: const EdgeInsets.all(12),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          onPressed: () async {
            HapticFeedback.lightImpact();
            await SharePlus.instance.share(ShareParams(text: aiText));
          },
        ),
      );
    }

    if (hasHandoffPrompt && showSubtleHandoff) {
      rowButtons.add(
        IconButton(
          key: ValueKey<String>('handoff_gemini_btn_$messageIndex'),
          icon: const Icon(Icons.auto_awesome_outlined),
          iconSize: 24,
          color: scheme.onSurfaceVariant,
          tooltip: _dictOrDefault(
            dict,
            'handoff_tooltip',
            'Ask Google Gemini',
          ),
          padding: const EdgeInsets.all(12),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          onPressed: () {
            HapticFeedback.lightImpact();
            _triggerGeminiHandoff(
              context: context,
              dict: dict,
              userPrompt: userPrompt,
              priorTurns: priorTurns,
              aiFailureText: aiText,
            );
          },
        ),
      );
    }

    if (rowButtons.isEmpty && !showProactivePill && perfStatsLabel == null) {
      return const SizedBox.shrink();
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 6, top: 2, bottom: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (perfStatsLabel != null)
              Padding(
                padding: const EdgeInsets.only(left: 6, top: 2, bottom: 2),
                child: Text(
                  perfStatsLabel,
                  key: ValueKey<String>('ai_perf_stats_$messageIndex'),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
                      ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (rowButtons.isNotEmpty)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: rowButtons,
              ),
            if (showProactivePill) ...[
              if (rowButtons.isNotEmpty) const SizedBox(height: 4),
              ActionChip(
                key: ValueKey<String>('handoff_gemini_pill_$messageIndex'),
                avatar: Icon(
                  Icons.auto_awesome_rounded,
                  size: 16,
                  color: scheme.onSecondaryContainer,
                ),
                label: Text(
                  _dictOrDefault(
                    dict,
                    'handoff_pill_label',
                    'I know a guy… Ask Google Gemini',
                  ),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: scheme.onSecondaryContainer,
                      ),
                ),
                backgroundColor: scheme.secondaryContainer,
                side: BorderSide.none,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  HapticFeedback.lightImpact();
                  _triggerGeminiHandoff(
                    context: context,
                    dict: dict,
                    userPrompt: userPrompt,
                    priorTurns: priorTurns,
                    aiFailureText: aiText,
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  static Widget _buildRemoteImageThumbnail(
    BuildContext context,
    String imageUrl,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () {
        showDialog<void>(
          context: context,
          builder: (dialogContext) => Dialog(
            backgroundColor: Colors.black87,
            insetPadding: const EdgeInsets.all(16),
            child: Stack(
              alignment: Alignment.center,
              children: [
                InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 4.0,
                  child: Image.network(
                    imageUrl,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => Icon(
                      Icons.broken_image_outlined,
                      color: scheme.onSurfaceVariant,
                      size: 48,
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: IconButton.filledTonal(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 200),
          child: Image.network(
            imageUrl,
            fit: BoxFit.cover,
            height: 200,
            errorBuilder: (_, __, ___) => Container(
              height: 120,
              width: 160,
              color: scheme.surfaceContainerHighest,
              alignment: Alignment.center,
              child: Icon(
                Icons.broken_image_outlined,
                color: scheme.onSurfaceVariant,
                size: 32,
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> chatlog({
    required String aiChunk,
    String? aiThoughtChunk,
    required String lastUser,
    required List conversation,
    required BuildContext context,
    String? pendingUserImagePath,
    Dictionary? dict,
    bool isContinuing = false,
    bool? isLoading,
    bool? isError,
    String? assistantAuthor,
    String? userAuthor,
    DateTime? streamingMessageTime,
    DateTime? streamingUserMessageTime,
    bool? isSpeechAvailable,
    bool? isVoiceSpeaking,
    int? speakingMessageIndex,
    void Function(String rawText, int messageIndex)? onSpeakMessage,
    VoidCallback? onStopSpeaking,
    bool? showLiveThoughts,
    bool? showPerformanceStats,
  }) {
    final PaiosChatController? controller = maybeReadChatController(context);

    final bool effectiveShowLiveThoughts = showLiveThoughts ??
        _readControllerBool(controller, (d) => d.showLiveThoughts, true);
    final bool effectiveShowPerformanceStats =
        showPerformanceStats ?? (controller?.showPerformanceStats ?? false);

    final bool effectiveSpeechAvailable =
        isSpeechAvailable ?? (controller?.isSpeechAvailable ?? false);
    final bool effectiveIsVoiceSpeaking =
        isVoiceSpeaking ?? (controller?.isVoiceSpeaking ?? false);
    final int? effectiveSpeakingIndex =
        speakingMessageIndex ?? controller?.speakingMessageIndex;
    final void Function(String rawText, int messageIndex)? effectiveOnSpeak =
        onSpeakMessage ??
            (controller != null
                ? (String rawText, int idx) =>
                    controller.speakMessage(rawText, messageIndex: idx)
                : null);
    final VoidCallback? effectiveOnStopSpeaking = onStopSpeaking ??
        (controller != null ? () => controller.stopSpeaking() : null);

    final Dictionary? effectiveDict = dict ?? controller?.dict;
    final String effectiveThoughtChunk =
        aiThoughtChunk ?? (controller?.currentThoughtChunk ?? "");
    final bool effectiveIsLoading =
        isLoading ?? (controller?.isLoading ?? false);
    final bool effectiveIsError = isError ?? (controller?.isError ?? false);
    final String resolvedAssistantAuthor =
        (assistantAuthor != null && assistantAuthor.trim().isNotEmpty)
            ? assistantAuthor.trim()
            : (controller?.assistantAuthorLabel ?? 'Gemini Nano');
    final String resolvedUserAuthor =
        (userAuthor != null && userAuthor.trim().isNotEmpty)
            ? userAuthor.trim()
            : _dictOrDefault(effectiveDict, 'chat_author_you', 'You');
    final DateTime? effectiveAiTime =
        streamingMessageTime ?? controller?.streamingMessageTime;
    final DateTime? effectiveUserTime =
        streamingUserMessageTime ?? controller?.streamingUserMessageTime;

    final String thinkingInProgressLabel = _dictOrDefault(
      effectiveDict,
      'thinking_in_progress',
      'Thinking...',
    );
    final String thoughtProcessLabel = _dictOrDefault(
      effectiveDict,
      'thought_process',
      'Thought process',
    );
    final String continuingLabel = _dictOrDefault(
      effectiveDict,
      'model_continuing',
      'Continuing response…',
    );
    final MarkdownStyleSheet aiStyleSheet = _buildAiMarkdownStyleSheet(context);

    final List<Widget> splits = [];
    final int lastUserIdx =
        conversation.lastIndexWhere((m) => _senderOf(m) == "User");
    final int lastGeminiIdx =
        conversation.lastIndexWhere((m) => _senderOf(m) == "Gemini");

    for (int i = 0; i < conversation.length; i++) {
      final rawLine = conversation[i];
      if (rawLine is! Map) continue;
      final String sender = _senderOf(rawLine);

      if (sender == "System") {
        // System tool results are attached to the corresponding ToolCallBubble
        continue;
      }

      final ChatMessage parsed = ChatMessage.fromLegacyMap(rawLine);
      final bool isUser = parsed.isUser;
      final String rawMsg = parsed.message;
      final String effectiveAuthor =
          (parsed.author != null && parsed.author!.trim().isNotEmpty)
              ? parsed.author!.trim()
              : (isUser ? resolvedUserAuthor : resolvedAssistantAuthor);

      if (isUser) {
        bool hasLocalImage =
            parsed.imageBytes != null && parsed.imageBytes!.isNotEmpty;
        if (!hasLocalImage &&
            parsed.imagePath != null &&
            parsed.imagePath!.isNotEmpty) {
          hasLocalImage = _imagePathExists(parsed.imagePath);
        }
        final String? rawImageUrl = rawLine['imageUrl']?.toString().trim();
        final String? remoteBaseUrl = controller?.remoteBaseUrl;
        final String? resolvedImageUrl = (!hasLocalImage &&
                rawImageUrl != null &&
                rawImageUrl.isNotEmpty &&
                remoteBaseUrl != null &&
                remoteBaseUrl.isNotEmpty)
            ? (rawImageUrl.startsWith('http://') ||
                    rawImageUrl.startsWith('https://')
                ? rawImageUrl
                : '$remoteBaseUrl$rawImageUrl')
            : null;
        final bool hasValidImage = hasLocalImage || resolvedImageUrl != null;
        if (rawMsg.isNotEmpty || hasValidImage) {
          splits.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: ChatMessageBubble(
                showAvatar: false,
                message: parsed.copyWith(
                  sender: sender.isNotEmpty ? sender : 'User',
                  isUser: true,
                  author: effectiveAuthor,
                ),
                customContent: resolvedImageUrl != null
                    ? _buildRemoteImageThumbnail(context, resolvedImageUrl)
                    : null,
              ),
            ),
          );
        }
        continue;
      }

      // Only skip trailing duplicate matching the streaming AI chunk
      if (i == lastGeminiIdx &&
          aiChunk.isNotEmpty &&
          (rawMsg == aiChunk || aiChunk.startsWith(rawMsg))) {
        continue;
      }

      final toolCall = rawMsg.isNotEmpty ? _extractToolCall(rawMsg) : null;
      if (toolCall != null) {
        String? toolResult;
        if (i + 1 < conversation.length) {
          final nextLine = conversation[i + 1];
          if (nextLine is Map && _senderOf(nextLine) == "System") {
            final nextMsg = nextLine["message"]?.toString() ?? "";
            if (nextMsg.startsWith("[TOOL RESULT:")) {
              final match =
                  RegExp(r'^\[TOOL RESULT:\s*([\s\S]*)\]$').firstMatch(nextMsg.trim());
              toolResult = match != null ? match.group(1) : nextMsg;
            } else {
              toolResult = nextMsg;
            }
          }
        }
        final String toolPreamble = _extractToolCallPreamble(rawMsg);
        splits.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ChatMessageBubble(
              showAvatar: false,
              thoughtProcessLabel: thoughtProcessLabel,
              thinkingInProgressLabel: thinkingInProgressLabel,
              markdownStyleSheet: aiStyleSheet,
              message: parsed.copyWith(
                sender: sender.isNotEmpty ? sender : 'Gemini',
                isUser: false,
                author: effectiveAuthor,
                message: toolPreamble,
              ),
              customContent: ToolCallBubble(
                toolCall: toolCall,
                rawMessage: rawMsg,
                toolResult: toolResult,
                dict: effectiveDict,
                embeddedInBubble: true,
                isInProgress:
                    toolResult == null && i == conversation.length - 1,
              ),
            ),
          ),
        );
        continue;
      }

      String? effectiveThoughts = parsed.thoughts;
      String effectiveMessage = rawMsg;
      if (!parsed.hasThoughts && rawMsg.isNotEmpty) {
        final extracted = _extractRetroactiveThoughts(rawMsg);
        if (extracted.thoughts != null || extracted.answer != rawMsg) {
          effectiveThoughts = extracted.thoughts;
          effectiveMessage = extracted.answer;
        }
      } else if (rawMsg.isNotEmpty) {
        effectiveMessage = _stripLeakedControlTokens(rawMsg);
      }
      if (effectiveThoughts != null && effectiveThoughts.isNotEmpty) {
        effectiveThoughts = _stripLeakedControlTokens(effectiveThoughts);
      }
      final bool hasEffectiveThoughts =
          effectiveThoughts != null && effectiveThoughts.trim().isNotEmpty;

      if (effectiveMessage.isNotEmpty || hasEffectiveThoughts) {
        final bool isActiveLastHistoryAi = isContinuing &&
            aiChunk.isEmpty &&
            lastUser.isEmpty &&
            i == lastGeminiIdx &&
            i > lastUserIdx;
        final bool hasAnswerText = effectiveMessage.trim().isNotEmpty;
        final bool isCompletedHistoryAi =
            !isActiveLastHistoryAi && (hasAnswerText || hasEffectiveThoughts);
        final bool showReadAloud =
            effectiveSpeechAvailable && !isActiveLastHistoryAi && hasAnswerText;
        final handoffContext = isCompletedHistoryAi
            ? _extractTurnContextForHandoff(conversation, i, lastUser)
            : (userPrompt: '', priorTurns: const <Map<String, dynamic>>[]);
        final bool showHandoff =
            isCompletedHistoryAi && handoffContext.userPrompt.isNotEmpty;
        final bool isHistoryError = effectiveIsError &&
            aiChunk.isEmpty &&
            i == lastGeminiIdx &&
            i > lastUserIdx;
        final bool isSpeakingThis =
            effectiveIsVoiceSpeaking && effectiveSpeakingIndex == i;
        final String? perfStatsLabel =
            (effectiveShowPerformanceStats && isCompletedHistoryAi)
                ? _formatPerfStatsLabel(rawLine)
                : null;
        final Widget bubble = ChatMessageBubble(
          showAvatar: false,
          thoughtProcessLabel: thoughtProcessLabel,
          thinkingInProgressLabel: thinkingInProgressLabel,
          markdownStyleSheet: aiStyleSheet,
          message: parsed.copyWith(
            sender: sender.isNotEmpty ? sender : 'Gemini',
            isUser: false,
            author: effectiveAuthor,
            message: effectiveMessage,
            thoughts: effectiveThoughts,
            isThinkingStreaming: false,
            isLoading: isActiveLastHistoryAi,
            loadingLabel: isActiveLastHistoryAi ? continuingLabel : null,
            clearLoadingLabel: !isActiveLastHistoryAi,
          ),
        );
        final String actionsAiText =
            hasAnswerText ? effectiveMessage : (effectiveThoughts ?? '');
        splits.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: (isCompletedHistoryAi || showReadAloud || showHandoff)
                ? _TapRevealAiMessage(
                    key: ValueKey<String>('ai_message_reveal_$i'),
                    bubble: bubble,
                    enableTapReveal: isCompletedHistoryAi || showHandoff,
                    dict: effectiveDict,
                    actionsBuilder: (ctx, isExpanded) => _buildAiMessageActions(
                      context: ctx,
                      aiText: actionsAiText,
                      messageIndex: i,
                      dict: effectiveDict,
                      showReadAloud: showReadAloud,
                      isSpeakingThis: isSpeakingThis,
                      onSpeakMessage: effectiveOnSpeak,
                      onStopSpeaking: effectiveOnStopSpeaking,
                      userPrompt: handoffContext.userPrompt,
                      priorTurns: handoffContext.priorTurns,
                      isError: isHistoryError,
                      showSubtleHandoff: isExpanded,
                      perfStatsLabel: perfStatsLabel,
                    ),
                  )
                : bubble,
          ),
        );
      }
    }

    bool hasPendingImage = false;
    if (pendingUserImagePath != null && pendingUserImagePath.isNotEmpty) {
      hasPendingImage = _imagePathExists(pendingUserImagePath, useCache: false);
    }

    // Determine if the pending user prompt is already committed in the conversation list
    // (e.g., during tool execution / synthesis where _handleToolCall committed it prior to tool calls).
    bool isPendingUserCommitted = false;
    if (lastUser.isNotEmpty && lastUserIdx != -1) {
      final lastUserMsg =
          (conversation[lastUserIdx] as Map)["message"]?.toString() ?? "";
      if (lastUserMsg == lastUser) {
        final hasToolCallOrResult = conversation.sublist(lastUserIdx + 1).any(
          (m) =>
              m is Map &&
              (_senderOf(m) == "System" ||
                  (_senderOf(m) == "Gemini" &&
                      _extractToolCall(m["message"]?.toString() ?? "") != null)),
        );
        if (hasToolCallOrResult || lastUserIdx > lastGeminiIdx) {
          isPendingUserCommitted = true;
        }
      }
    }

    if ((lastUser.isNotEmpty || hasPendingImage) && !isPendingUserCommitted) {
      splits.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: ChatMessageBubble(
            showAvatar: false,
            message: ChatMessage(
              sender: 'User',
              author: resolvedUserAuthor,
              message: lastUser,
              isUser: true,
              timestamp: effectiveUserTime,
              imagePath: hasPendingImage ? pendingUserImagePath : null,
            ),
          ),
        ),
      );
    }

    final String trimmedLiveThought = effectiveShowLiveThoughts
        ? _stripLeakedControlTokens(effectiveThoughtChunk).trim()
        : '';
    final bool hasLiveThought = trimmedLiveThought.isNotEmpty;
    final bool hasAiChunk = aiChunk.isNotEmpty;
    final bool isWaitingInitial =
        effectiveIsLoading && !hasAiChunk && !isContinuing;
    final bool isActiveContinuing = isContinuing && (isLoading ?? true);
    final bool hasCommittedAiForContinuation = isContinuing &&
        !hasAiChunk &&
        lastUser.isEmpty &&
        lastGeminiIdx != -1 &&
        lastGeminiIdx > lastUserIdx;
    final bool shouldRenderActiveAiBubble = hasAiChunk ||
        hasLiveThought ||
        (isWaitingInitial && !hasCommittedAiForContinuation);

    if (shouldRenderActiveAiBubble) {
      final completeTool = hasAiChunk ? _extractToolCall(aiChunk) : null;
      if (hasAiChunk &&
          (completeTool != null || _looksLikeStreamingToolDraft(aiChunk))) {
        final streamingTool = completeTool ?? _extractPartialToolCall(aiChunk);
        final String streamingPreamble = _extractToolCallPreamble(aiChunk);
        splits.add(
          Padding(
            key: const ValueKey<String>('active_ai_bubble'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ChatMessageBubble(
              showAvatar: false,
              thoughtProcessLabel: thoughtProcessLabel,
              thinkingInProgressLabel: thinkingInProgressLabel,
              markdownStyleSheet: aiStyleSheet,
              message: ChatMessage(
                sender: 'Gemini',
                author: resolvedAssistantAuthor,
                message: streamingPreamble,
                isUser: false,
                timestamp: effectiveAiTime,
                thoughts: hasLiveThought ? trimmedLiveThought : null,
                isThinkingStreaming: hasLiveThought && !hasAiChunk,
                isLoading: isActiveContinuing,
                loadingLabel: isActiveContinuing ? continuingLabel : null,
              ),
              customContent: ToolCallBubble(
                toolCall: streamingTool,
                rawMessage: aiChunk,
                toolResult: null,
                dict: effectiveDict,
                embeddedInBubble: true,
                isInProgress: true,
              ),
            ),
          ),
        );
      } else {
        final bool activeBubbleLoading =
            isWaitingInitial || isActiveContinuing;
        final bool isCompletedActiveBubble = !activeBubbleLoading &&
            !effectiveIsLoading &&
            hasAiChunk &&
            aiChunk.trim().isNotEmpty;
        final int activeMessageIndex = (lastGeminiIdx != -1 &&
                conversation[lastGeminiIdx] is Map &&
                ((conversation[lastGeminiIdx] as Map)['message']?.toString() ==
                        aiChunk ||
                    aiChunk.startsWith(
                        (conversation[lastGeminiIdx] as Map)['message']
                                ?.toString() ??
                            '')))
            ? lastGeminiIdx
            : conversation.length;
        final bool showActiveReadAloud =
            effectiveSpeechAvailable && isCompletedActiveBubble;
        final activeHandoffContext = isCompletedActiveBubble
            ? _extractTurnContextForHandoff(
                conversation,
                activeMessageIndex,
                lastUser,
              )
            : (userPrompt: '', priorTurns: const <Map<String, dynamic>>[]);
        final bool showActiveHandoff = isCompletedActiveBubble &&
            activeHandoffContext.userPrompt.isNotEmpty;
        final bool isSpeakingActive = effectiveIsVoiceSpeaking &&
            effectiveSpeakingIndex == activeMessageIndex;
        final String? activePerfStatsLabel = (effectiveShowPerformanceStats &&
                isCompletedActiveBubble &&
                activeMessageIndex < conversation.length &&
                conversation[activeMessageIndex] is Map)
            ? _formatPerfStatsLabel(conversation[activeMessageIndex] as Map)
            : null;
        final String displayAiChunk = _stripLeakedControlTokens(aiChunk);
        final Widget activeBubble = ChatMessageBubble(
          showAvatar: false,
          thoughtProcessLabel: thoughtProcessLabel,
          thinkingInProgressLabel: thinkingInProgressLabel,
          markdownStyleSheet: aiStyleSheet,
          message: ChatMessage(
            sender: 'Gemini',
            author: resolvedAssistantAuthor,
            message: displayAiChunk,
            isUser: false,
            timestamp: effectiveAiTime,
            thoughts: hasLiveThought ? trimmedLiveThought : null,
            isThinkingStreaming: hasLiveThought && !hasAiChunk,
            isLoading: activeBubbleLoading,
            loadingLabel: isActiveContinuing ? continuingLabel : null,
          ),
        );
        splits.add(
          Padding(
            key: const ValueKey<String>('active_ai_bubble'),
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: (isCompletedActiveBubble ||
                    showActiveReadAloud ||
                    showActiveHandoff)
                ? _TapRevealAiMessage(
                    key: ValueKey<String>(
                      'ai_message_reveal_$activeMessageIndex',
                    ),
                    bubble: activeBubble,
                    enableTapReveal:
                        isCompletedActiveBubble || showActiveHandoff,
                    dict: effectiveDict,
                    actionsBuilder: (ctx, isExpanded) => _buildAiMessageActions(
                      context: ctx,
                      aiText: displayAiChunk,
                      messageIndex: activeMessageIndex,
                      dict: effectiveDict,
                      showReadAloud: showActiveReadAloud,
                      isSpeakingThis: isSpeakingActive,
                      onSpeakMessage: effectiveOnSpeak,
                      onStopSpeaking: effectiveOnStopSpeaking,
                      userPrompt: activeHandoffContext.userPrompt,
                      priorTurns: activeHandoffContext.priorTurns,
                      isError: effectiveIsError,
                      showSubtleHandoff: isExpanded,
                      perfStatsLabel: activePerfStatsLabel,
                    ),
                  )
                : activeBubble,
          ),
        );
      }
    }
    return splits;
  }
}

typedef TextPart = text;

/// Displays user feedback for a [CloudHandoffService.handoffToGemini] outcome,
/// including a fallback copy dialog when browser clipboard access is blocked
/// on insecure HTTP LAN origins (`'web_no_clipboard'`).
Future<void> handleGeminiHandoffOutcome({
  required BuildContext context,
  required Dictionary? dict,
  required String outcome,
  required String payload,
}) async {
  if (!context.mounted) return;
  if (outcome == 'web') {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          text._dictOrDefault(
            dict,
            'handoff_web_copied',
            'Prompt copied — paste it into Google Gemini',
          ),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  } else if (outcome == 'web_no_clipboard') {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final scheme = theme.colorScheme;
        return AlertDialog(
          title: Text(
            text._dictOrDefault(
              dict,
              'handoff_web_copy_title',
              'Copy prompt for Google Gemini',
            ),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  text._dictOrDefault(
                    dict,
                    'handoff_web_copy_desc',
                    'Browser clipboard is restricted on local HTTP connections. Copy the prompt below and paste it into Google Gemini.',
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 240),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        payload,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                text._dictOrDefault(dict, 'close', 'Close'),
              ),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: Text(
                text._dictOrDefault(
                  dict,
                  'handoff_open_gemini',
                  'Open Google Gemini',
                ),
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                CloudHandoffService.openGeminiWeb();
              },
            ),
          ],
        );
      },
    );
  } else if (outcome == 'failed') {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          text._dictOrDefault(
            dict,
            'handoff_failed',
            'Could not open Google Gemini',
          ),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

/// Wraps an AI [ChatMessageBubble] with a translucent pointer listener so a
/// clean tap toggles the subtle Cloud Gemini handoff action alongside the
/// bubble's own timestamp metadata without losing the gesture arena.
class _TapRevealAiMessage extends StatefulWidget {
  final Widget bubble;
  final Widget Function(BuildContext context, bool isExpanded) actionsBuilder;
  final bool enableTapReveal;
  final Dictionary? dict;

  const _TapRevealAiMessage({
    super.key,
    required this.bubble,
    required this.actionsBuilder,
    required this.enableTapReveal,
    this.dict,
  });

  @override
  State<_TapRevealAiMessage> createState() => _TapRevealAiMessageState();
}

class _TapRevealAiMessageState extends State<_TapRevealAiMessage> {
  bool _isExpanded = false;
  int? _activePointer;
  Offset? _pointerDownPosition;
  Duration? _pointerDownTime;

  void _onPointerDown(PointerDownEvent event) {
    if (!widget.enableTapReveal) return;
    if (_activePointer != null) return;
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton) {
      return;
    }
    _activePointer = event.pointer;
    _pointerDownPosition = event.position;
    _pointerDownTime = event.timeStamp;
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;
    final Offset? startPos = _pointerDownPosition;
    final Duration? startTime = _pointerDownTime;
    _resetPointer();
    if (!widget.enableTapReveal || startPos == null || startTime == null) {
      return;
    }
    final double distance = (event.position - startPos).distance;
    final int elapsedMs = (event.timeStamp - startTime).inMilliseconds;
    if (distance < 12.0 && elapsedMs >= 0 && elapsedMs < 400) {
      setState(() {
        _isExpanded = !_isExpanded;
      });
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_activePointer == event.pointer) {
      _resetPointer();
    }
  }

  void _resetPointer() {
    _activePointer = null;
    _pointerDownPosition = null;
    _pointerDownTime = null;
  }

  void _toggleExpanded() {
    if (!widget.enableTapReveal) return;
    setState(() {
      _isExpanded = !_isExpanded;
    });
  }

  @override
  Widget build(BuildContext context) {
    final Widget actions = widget.actionsBuilder(context, _isExpanded);
    final String? toggleLabel = widget.enableTapReveal
        ? (widget.dict != null &&
                widget.dict!.value('a11y_toggle_message_actions').isNotEmpty
            ? widget.dict!.value('a11y_toggle_message_actions')
            : 'Toggle message actions')
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: widget.enableTapReveal,
          label: toggleLabel,
          onTap: widget.enableTapReveal ? _toggleExpanded : null,
          onLongPress: widget.enableTapReveal ? _toggleExpanded : null,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: widget.bubble,
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topLeft,
          child: actions,
        ),
      ],
    );
  }
}

/// Formats an epoch-ms [int], numeric/ISO [String], or [DateTime] into a
/// localized relative time string (e.g. `"just now"`, `"5 minutes ago"`).
String formatTimeAgo(dynamic time, [Dictionary? dict]) {
  late DateTime pastTimestamp;
  if (time is int) {
    pastTimestamp = DateTime.fromMillisecondsSinceEpoch(time);
  } else if (time is String) {
    final parsedInt = int.tryParse(time.trim());
    if (parsedInt != null) {
      pastTimestamp = DateTime.fromMillisecondsSinceEpoch(parsedInt);
    } else {
      final parsedDt = DateTime.tryParse(time.trim());
      if (parsedDt == null) return '';
      pastTimestamp = parsedDt;
    }
  } else if (time is DateTime) {
    pastTimestamp = time;
  } else {
    return '';
  }

  final Duration difference = DateTime.now().difference(pastTimestamp);
  final int seconds = difference.inSeconds.abs();
  final int minutes = difference.inMinutes.abs();
  final int hours = difference.inHours.abs();
  final int days = difference.inDays.abs();

  if (seconds < 60) {
    return text._dictOrDefault(dict, 'just_now', 'just now');
  }

  final int value;
  final String singularKey;
  final String singularFallback;
  final String pluralKey;
  final String pluralFallback;

  if (minutes < 60) {
    value = minutes;
    singularKey = 'minute_singular';
    singularFallback = text._dictOrDefault(dict, 'minute', 'minute');
    pluralKey = 'minutes_plural';
    pluralFallback = text._dictOrDefault(dict, 'minutes', 'minutes');
  } else if (hours < 24) {
    value = hours;
    singularKey = 'hour_singular';
    singularFallback = text._dictOrDefault(dict, 'hour', 'hour');
    pluralKey = 'hours_plural';
    pluralFallback = text._dictOrDefault(dict, 'hours', 'hours');
  } else if (days < 30) {
    value = days;
    singularKey = 'day_singular';
    singularFallback = text._dictOrDefault(dict, 'day', 'day');
    pluralKey = 'days_plural';
    pluralFallback = text._dictOrDefault(dict, 'days', 'days');
  } else if (days < 365) {
    value = (days / 30).round();
    singularKey = 'month_singular';
    singularFallback = text._dictOrDefault(dict, 'month', 'month');
    pluralKey = 'months_plural';
    pluralFallback = text._dictOrDefault(dict, 'months', 'months');
  } else {
    value = (days / 365).round();
    singularKey = 'year_singular';
    singularFallback = text._dictOrDefault(dict, 'year', 'year');
    pluralKey = 'years_plural';
    pluralFallback = text._dictOrDefault(dict, 'years', 'years');
  }

  final String unit = value == 1
      ? text._dictOrDefault(dict, singularKey, singularFallback)
      : text._dictOrDefault(dict, pluralKey, pluralFallback);
  final String agoLabel = text._dictOrDefault(dict, 'ago', 'ago');
  return '$value $unit $agoLabel';
}
