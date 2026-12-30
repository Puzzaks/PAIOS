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
    final dynamic rawTtft = rawLine['ttftMs'];
    final dynamic rawTokPerSec = rawLine['tokPerSec'];
    final dynamic rawTokenCount = rawLine['tokenCount'];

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
    r'</?(?:think|thought)\s*>|<\|channel>\s*thought|<channel\|>',
    caseSensitive: false,
  );
  static final RegExp _closedThinkBlockRegex = RegExp(
    r'<(?:think|thought)\s*>([\s\S]*?)</(?:think|thought)\s*>|<\|channel>\s*thought([\s\S]*?)<channel\|>',
    caseSensitive: false,
  );
  static final RegExp _openThinkTagRegex = RegExp(
    r'<(?:think|thought)\s*>|<\|channel>\s*thought',
    caseSensitive: false,
  );
  static final RegExp _closeThinkTagRegex = RegExp(
    r'</(?:think|thought)\s*>|<channel\|>',
    caseSensitive: false,
  );
  static final RegExp _leakedControlTokenRegex = RegExp(
    r'</?untrusted\s+tool\s+output>|<\|im_end\|>|<end_of_turn>|<\|eot_id\|>|<channel\|>|<\|channel>',
    caseSensitive: false,
  );

  static String _stripLeakedControlTokens(String raw) {
    if (raw.isEmpty || !raw.contains('<')) return raw;
    return raw.replaceAll(_leakedControlTokenRegex, '');
  }

  /// Retroactively separates `<think>...</think>`, `<thought>...</thought>`,
  /// and Gemma 4 `<|channel>thought...<channel|>` blocks (including orphan
  /// closing tags or unclosed opening tags) from committed AI messages and
  /// strips stray leaked wrapper/control tokens.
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
      final String body =
          _stripLeakedControlTokens(m.group(1) ?? m.group(2) ?? '').trim();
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
    String aiThoughtChunk = "",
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
    final bool effectiveShowPerformanceStats = showPerformanceStats ??
        _readControllerBool(controller, (d) => d.showPerformanceStats, false);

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
    final String effectiveThoughtChunk = aiThoughtChunk.isNotEmpty
        ? aiThoughtChunk
        : (controller?.currentThoughtChunk ?? "");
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
                message: '',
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
                message: '',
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

/// Collapsible Material 3 pill/card displaying Gemini Nano's reasoning trace
/// above the corresponding assistant response.
class ThoughtProcessBubble extends StatefulWidget {
  final String thought;
  final bool isStreaming;
  final Dictionary? dict;

  const ThoughtProcessBubble({
    super.key,
    required this.thought,
    this.isStreaming = false,
    this.dict,
  });

  @override
  State<ThoughtProcessBubble> createState() => _ThoughtProcessBubbleState();
}

class _ThoughtProcessBubbleState extends State<ThoughtProcessBubble>
    with SingleTickerProviderStateMixin {
  late bool _isExpanded;
  bool _userToggled = false;
  late final AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _isExpanded = widget.isStreaming;
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      lowerBound: 0.45,
      upperBound: 1.0,
    );
    if (widget.isStreaming) {
      _pulseController.repeat(reverse: true);
    } else {
      _pulseController.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant ThoughtProcessBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isStreaming != oldWidget.isStreaming) {
      if (widget.isStreaming) {
        _pulseController.repeat(reverse: true);
      } else {
        _pulseController.stop();
        _pulseController.value = 1.0;
      }
      if (!_userToggled) {
        _isExpanded = widget.isStreaming;
      }
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dict = widget.dict;

    final String label = widget.isStreaming
        ? text._dictOrDefault(dict, 'thinking_in_progress', 'Thinking...')
        : text._dictOrDefault(dict, 'thought_process', 'Thought process');

    return LayoutBuilder(
      builder: (context, constraints) {
        final double availableWidth =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : (MediaQuery.maybeSizeOf(context)?.width ?? 400.0);
        // Reserve left (4) + right (36) padding around the bubble.
        final double innerBudget = (availableWidth - 40.0).clamp(0.0, availableWidth);
        final double maxBubbleWidth = availableWidth < 220.0
            ? innerBudget
            : (availableWidth * 0.80).clamp(180.0, 560.0).clamp(0.0, innerBudget);

        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(
              left: 4.0,
              right: 36.0,
              top: 2.0,
              bottom: 2.0,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubbleWidth),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeInOut,
                alignment: Alignment.topLeft,
                child: Material(
                  color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: widget.isStreaming
                          ? colorScheme.tertiary.withValues(alpha: 0.45)
                          : colorScheme.outlineVariant.withValues(alpha: 0.45),
                      width: 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      setState(() {
                        _userToggled = true;
                        _isExpanded = !_isExpanded;
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12.0,
                        vertical: 8.0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FadeTransition(
                                opacity: _pulseController,
                                child: Container(
                                  padding: const EdgeInsets.all(5),
                                  decoration: BoxDecoration(
                                    color: colorScheme.tertiaryContainer,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.psychology_alt_rounded,
                                    size: 14,
                                    color: colorScheme.onTertiaryContainer,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: FadeTransition(
                                  opacity: _pulseController,
                                  child: Text(
                                    label,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              AnimatedRotation(
                                turns: _isExpanded ? 0.5 : 0.0,
                                duration: const Duration(milliseconds: 200),
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 18,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          if (_isExpanded) ...[
                            const SizedBox(height: 8),
                            Divider(
                              height: 1,
                              thickness: 1,
                              color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                            ),
                            const SizedBox(height: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 240),
                              child: SingleChildScrollView(
                                child: SelectableText(
                                  widget.thought,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Extracts and parses an M3x agentic tool call from [text], if present.
Map<String, dynamic>? _extractToolCall(String text) {
  return M3xToolCallParser.extract(text);
}

/// Returns true immediately as soon as [text] begins streaming a JSON/fenced tool draft.
bool looksLikeStreamingToolDraft(String text) {
  final trimmed = text.trimLeft();
  if (trimmed.isEmpty) return false;
  final lower = trimmed.toLowerCase();
  if (trimmed.startsWith('{') ||
      lower.startsWith('```json') ||
      RegExp(r'^```(?:json)?\s*\{', caseSensitive: false).hasMatch(trimmed)) {
    return true;
  }
  return M3xToolCallParser.looksLikeIncompleteToolCall(text);
}

bool _looksLikeStreamingToolDraft(String text) =>
    looksLikeStreamingToolDraft(text);

/// Uses full [M3xToolCallParser.extract] if complete, or regex-extracts partial fields mid-stream.
Map<String, dynamic> _extractPartialToolCall(String text) {
  final full = M3xToolCallParser.extract(text);
  if (full != null) return full;

  final partial = <String, dynamic>{};
  final toolMatch = RegExp(
    r'''["'](?:tool|name|method)["']\s*:\s*["']((?:\\.|[^"'\\\r\n])*)["']''',
  ).firstMatch(text);
  if (toolMatch != null) {
    final val = toolMatch.group(1)?.replaceAll(r'\_', '_').replaceAll(r'\"', '"').trim() ?? '';
    if (val.isNotEmpty) partial['tool'] = val;
  }

  final descMatch = RegExp(
    r'''["']description["']\s*:\s*["']((?:\\.|[^"'\\\r\n])*)["']''',
  ).firstMatch(text);
  if (descMatch != null) {
    final val = descMatch.group(1)?.replaceAll(r'\_', '_').replaceAll(r'\"', '"').trim() ?? '';
    if (val.isNotEmpty) partial['description'] = val;
  }

  final appMatch = RegExp(
    r'''["']app["']\s*:\s*["']((?:\\.|[^"'\\\r\n])*)["']''',
  ).firstMatch(text);
  if (appMatch != null) {
    final val = appMatch.group(1)?.replaceAll(r'\_', '_').replaceAll(r'\"', '"').trim() ?? '';
    if (val.isNotEmpty) partial['app'] = val;
  }

  return partial;
}

bool _isVerboseToolDescription(String? desc) {
  final trimmed = desc?.trim() ?? '';
  if (trimmed.isEmpty || trimmed.length > 44) return true;
  final lower = trimmed.toLowerCase();
  return lower.startsWith('returns ') ||
      lower.startsWith('checks whether ') ||
      lower.startsWith('provides ') ||
      lower.startsWith('retrieves ') ||
      lower.startsWith('lists ') ||
      lower.startsWith('searches official ');
}

String _humanizeToolName(String toolName, {String appName = '', Dictionary? dict}) {
  final trimmed = toolName.trim();
  if (trimmed.isEmpty) {
    return text._dictOrDefault(dict, 'tool_selecting', 'Selecting a tool...');
  }
  final lower = trimmed.toLowerCase();
  if (lower == 'query_aicore_documentation') {
    return text._dictOrDefault(dict, 'tool_searching_docs', 'Searching documentation');
  }
  if (lower == 'inspect_screen') {
    return text._dictOrDefault(dict, 'tool_inspecting_screen', 'Inspecting screen');
  }
  if (lower == 'get_battery_status') {
    return text._dictOrDefault(dict, 'tool_checking_battery', 'Checking battery');
  }
  if (lower == 'wikipedia_summary') {
    return text._dictOrDefault(dict, 'tool_searching_wikipedia', 'Searching Wikipedia');
  }
  if (lower == 'wikipedia_details') {
    return text._dictOrDefault(dict, 'tool_reading_wikipedia', 'Reading Wikipedia');
  }
  if (lower == 'web_search' || lower == 'duckduckgo_search') {
    return text._dictOrDefault(dict, 'tool_searching_web', 'Searching the web');
  }
  if (lower == 'weather_forecast') {
    return text._dictOrDefault(dict, 'tool_checking_weather', 'Checking weather');
  }

  final normalized = trimmed
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .toLowerCase();
  final rawTokens = normalized
      .split(RegExp(r'[_\-.:/\s]+'))
      .where((t) => t.isNotEmpty)
      .toList();

  final appSlug = appName.trim().toLowerCase().split('.').last;
  final prefixes = <String>{
    'alerts',
    'demo',
    'ptk',
    'paios',
    'geminilocal',
    'ggscanus',
    'binotool',
    'the2k48',
    'm3x',
    'mesh',
    'app',
    if (appSlug.isNotEmpty) appSlug,
  };
  while (rawTokens.length > 1 && prefixes.contains(rawTokens.first)) {
    rawTokens.removeAt(0);
  }
  if (rawTokens.isEmpty) {
    return text._dictOrDefault(dict, 'tool_selecting', 'Selecting a tool...');
  }

  const verbMap = <String, String>{
    'get': 'Checking',
    'check': 'Checking',
    'fetch': 'Fetching',
    'read': 'Reading',
    'list': 'Listing',
    'search': 'Searching',
    'query': 'Searching',
    'find': 'Finding',
    'run': 'Running',
    'exec': 'Running',
    'execute': 'Running',
    'create': 'Creating',
    'add': 'Adding',
    'update': 'Updating',
    'set': 'Setting',
    'delete': 'Deleting',
    'remove': 'Removing',
    'sync': 'Syncing',
    'refresh': 'Refreshing',
    'open': 'Opening',
    'launch': 'Opening',
    'toggle': 'Toggling',
    'analyze': 'Analyzing',
    'inspect': 'Inspecting',
    'ping': 'Pinging',
    'send': 'Sending',
  };
  const listAdjectives = <String>{
    'active',
    'all',
    'open',
    'recent',
    'pending',
    'enabled',
    'installed',
    'available',
  };

  final first = rawTokens.first;
  final mappedVerb = verbMap[first];
  if (mappedVerb != null) {
    final rest = rawTokens.skip(1).take(3).toList();
    if (rest.isEmpty) {
      return first == 'ping' ? 'Pinging service' : '$mappedVerb status';
    }
    if (first == 'list' && rest.length == 1 && listAdjectives.contains(rest[0])) {
      return '$mappedVerb ${rest[0]} items';
    }
    return '$mappedVerb ${rest.join(' ')}';
  }

  final words = rawTokens.take(4).toList();
  final firstWord = words.first;
  final capitalized = '${firstWord[0].toUpperCase()}${firstWord.substring(1)}';
  return words.length > 1 ? '$capitalized ${words.skip(1).join(' ')}' : capitalized;
}

class _ParsedToolResult {
  final bool hasResult;
  final bool isError;
  final int? errorCode;
  final String? errorMessage;
  final String displayText;

  const _ParsedToolResult({
    required this.hasResult,
    required this.isError,
    this.errorCode,
    this.errorMessage,
    required this.displayText,
  });

  factory _ParsedToolResult.fromRaw(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return const _ParsedToolResult(
        hasResult: false,
        isError: false,
        displayText: '',
      );
    }

    const encoder = JsonEncoder.withIndent('  ');

    // System-recorded [TOOL ERROR ...] entry from AIEngine
    if (trimmed.startsWith('[TOOL ERROR')) {
      final errMatch = RegExp(
        r'^\[TOOL ERROR[^\]]*\]\s*([\s\S]*?)(?:\s+You MUST inform the user[\s\S]*)?$',
      ).firstMatch(trimmed);
      final cleaned = (errMatch?.group(1) ?? trimmed).trim();
      return _ParsedToolResult(
        hasResult: true,
        isError: true,
        errorMessage: cleaned,
        displayText: cleaned,
      );
    }

    try {
      final decoded = jsonDecode(trimmed);
      final pretty = encoder.convert(decoded);
      if (decoded is Map) {
        final errorField = decoded['error'];
        if (errorField is Map) {
          final codeVal = errorField['code'];
          final int? codeInt = codeVal is int
              ? codeVal
              : int.tryParse(codeVal?.toString() ?? '');
          final msg = errorField['message']?.toString();
          return _ParsedToolResult(
            hasResult: true,
            isError: true,
            errorCode: codeInt,
            errorMessage: msg,
            displayText: pretty,
          );
        }
        if (errorField != null &&
            errorField != false &&
            errorField.toString().trim().isNotEmpty) {
          return _ParsedToolResult(
            hasResult: true,
            isError: true,
            errorMessage: errorField.toString(),
            displayText: pretty,
          );
        }

        // Direct JSON-RPC / M3xToolError payload: {"code": -32603, "message": ...}
        final codeVal = decoded['code'];
        final int? codeInt = codeVal is int
            ? codeVal
            : int.tryParse(codeVal?.toString() ?? '');
        final bool isJsonRpcErr = codeInt != null &&
            codeInt < 0 &&
            decoded.containsKey('message');
        final bool isMcpErr = decoded['isError'] == true;
        if (isJsonRpcErr || isMcpErr) {
          return _ParsedToolResult(
            hasResult: true,
            isError: true,
            errorCode: codeInt,
            errorMessage: decoded['message']?.toString() ??
                decoded['detail']?.toString(),
            displayText: pretty,
          );
        }
      }
      return _ParsedToolResult(
        hasResult: true,
        isError: false,
        displayText: pretty,
      );
    } catch (_) {
      return _ParsedToolResult(
        hasResult: true,
        isError: false,
        displayText: trimmed,
      );
    }
  }
}

/// A dedicated Material 3 expandable card widget for agentic tool calls in chat.
class ToolCallBubble extends StatefulWidget {
  final Map<String, dynamic> toolCall;
  final String rawMessage;
  final String? toolResult;
  final Dictionary? dict;
  final bool embeddedInBubble;
  final bool? isInProgress;

  const ToolCallBubble({
    super.key,
    required this.toolCall,
    required this.rawMessage,
    this.toolResult,
    this.dict,
    this.embeddedInBubble = false,
    this.isInProgress,
  });

  @override
  State<ToolCallBubble> createState() => _ToolCallBubbleState();
}

class _ToolCallBubbleState extends State<ToolCallBubble> {
  bool _isExpanded = false;

  String _formatJson(dynamic data) {
    const encoder = JsonEncoder.withIndent('  ');
    try {
      if (data is String) {
        final decoded = jsonDecode(data);
        return encoder.convert(decoded);
      }
      return encoder.convert(data);
    } catch (_) {
      return data?.toString() ?? '';
    }
  }

  Map<String, dynamic> _extractArguments(dynamic rawArgs) {
    if (rawArgs is Map) {
      return Map<String, dynamic>.from(rawArgs);
    }
    if (rawArgs is String && rawArgs.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawArgs);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    return <String, dynamic>{};
  }

  Widget _buildCodePanel({
    required Color backgroundColor,
    required Color borderColor,
    required Color textColor,
    required String content,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: SingleChildScrollView(
          child: SelectableText(
            content,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              color: textColor,
            ),
          ),
        ),
      ),
    );
  }

  String? _resolveLiveSubAgentStatus(PaiosChatController? controller) {
    if (controller == null) return null;
    if (!controller.isLoading && !controller.isGenerating) return null;
    final String trimmed = controller.status.trim();
    if (trimmed.startsWith('Routing ') ||
        trimmed.startsWith('Calling ') ||
        trimmed.startsWith('Distilling ')) {
      return trimmed;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dict = widget.dict;

    final rawToolName = (widget.toolCall['tool'] ??
            widget.toolCall['name'] ??
            widget.toolCall['method'] ??
            '')
        .toString()
        .trim();
    final toolName = rawToolName.isEmpty ? 'tool' : rawToolName;
    final appName = (widget.toolCall['app'] ?? '').toString().trim();
    final arguments = _extractArguments(
      widget.toolCall['arguments'] ??
          widget.toolCall['params'] ??
          widget.toolCall['args'],
    );
    final desc = widget.toolCall['description']?.toString().trim();
    final parsedResult = _ParsedToolResult.fromRaw(widget.toolResult);

    final bool canShowLiveStatus =
        !parsedResult.hasResult && (widget.isInProgress ?? true);
    final PaiosChatController? controller =
        canShowLiveStatus ? maybeReadChatController(context) : null;

    final IconData toolIcon = parsedResult.isError
        ? Icons.error_outline_rounded
        : (rawToolName == 'query_aicore_documentation'
            ? Icons.menu_book_rounded
            : (rawToolName == 'inspect_screen'
                ? Icons.screenshot_monitor_rounded
                : (rawToolName.contains('battery')
                    ? Icons.battery_charging_full_rounded
                    : Icons.build_circle_outlined)));

    final String title;
    if (!_isVerboseToolDescription(desc)) {
      title = desc!;
    } else if (rawToolName.isEmpty) {
      title = text._dictOrDefault(dict, 'tool_selecting', 'Selecting a tool...');
    } else {
      title = _humanizeToolName(rawToolName, appName: appName, dict: dict);
    }

    final Color badgeBg = parsedResult.isError
        ? colorScheme.errorContainer
        : colorScheme.primaryContainer.withValues(alpha: 0.8);
    final Color badgeFg = parsedResult.isError
        ? colorScheme.onErrorContainer
        : colorScheme.onPrimaryContainer;

    final String resultLabelBase = text._dictOrDefault(dict, 'tool_result', 'Tool Result');
    final String resultLabel = parsedResult.isError && parsedResult.errorCode != null
        ? '$resultLabelBase (${parsedResult.errorCode})'
        : resultLabelBase;

    Widget buildBubble(String? liveSubAgentStatus) {
      final Color cardBorderColor = parsedResult.isError
          ? colorScheme.error.withValues(alpha: 0.55)
          : (liveSubAgentStatus != null
              ? colorScheme.primary.withValues(alpha: 0.45)
              : colorScheme.outlineVariant.withValues(alpha: 0.5));

      final Widget headerRow = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: badgeBg,
              shape: BoxShape.circle,
            ),
            child: Icon(
              toolIcon,
              size: 16,
              color: badgeFg,
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            fit: FlexFit.loose,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (liveSubAgentStatus != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(
                      key: const ValueKey<String>('tool_call_live_status'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 10,
                          height: 10,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.75,
                            color: colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            liveSubAgentStatus,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  )
                else if (parsedResult.isError &&
                    parsedResult.errorMessage != null &&
                    parsedResult.errorMessage!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      parsedResult.errorCode != null
                          ? '[${parsedResult.errorCode}] ${parsedResult.errorMessage}'
                          : parsedResult.errorMessage!,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.error,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          AnimatedRotation(
            turns: _isExpanded ? 0.5 : 0.0,
            duration: const Duration(milliseconds: 200),
            child: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 20,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );

      final Widget innerContent = Padding(
        padding: widget.embeddedInBubble
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            headerRow,
            if (_isExpanded) ...[
              SizedBox(height: widget.embeddedInBubble ? 10 : 12),
              Divider(
                height: 1,
                thickness: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
              const SizedBox(height: 10),

              // Tool Request
              Text(
                text._dictOrDefault(dict, 'tool_request', 'Tool Request'),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: colorScheme.primary,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 4),
              _buildCodePanel(
                backgroundColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
                borderColor: colorScheme.outlineVariant.withValues(alpha: 0.3),
                textColor: colorScheme.onSurface,
                content: _formatJson({
                  'tool': toolName,
                  if (widget.toolCall['app'] != null) 'app': widget.toolCall['app'],
                  if (desc != null && desc.isNotEmpty) 'description': desc,
                  'arguments': arguments,
                }),
              ),

              // Tool Result (if present)
              if (parsedResult.hasResult) ...[
                const SizedBox(height: 10),
                Text(
                  resultLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: parsedResult.isError
                        ? colorScheme.error
                        : colorScheme.secondary,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                _buildCodePanel(
                  backgroundColor: parsedResult.isError
                      ? colorScheme.errorContainer.withValues(alpha: 0.45)
                      : colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
                  borderColor: parsedResult.isError
                      ? colorScheme.error.withValues(alpha: 0.4)
                      : colorScheme.outlineVariant.withValues(alpha: 0.3),
                  textColor: parsedResult.isError
                      ? colorScheme.onErrorContainer
                      : colorScheme.onSurface,
                  content: parsedResult.displayText,
                ),
              ],
            ],
          ],
        ),
      );

      if (widget.embeddedInBubble) {
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              HapticFeedback.lightImpact();
              setState(() {
                _isExpanded = !_isExpanded;
              });
            },
            child: innerContent,
          ),
        );
      }

      return LayoutBuilder(
        builder: (context, constraints) {
          final double availableWidth =
              constraints.hasBoundedWidth && constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : (MediaQuery.maybeSizeOf(context)?.width ?? 400.0);
          final double maxBubbleWidth = availableWidth < 200.0
              ? availableWidth
              : (availableWidth * 0.85).clamp(180.0, 560.0).clamp(0.0, availableWidth);

          return Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubbleWidth),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: cardBorderColor,
                    width: 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      setState(() {
                        _isExpanded = !_isExpanded;
                      });
                    },
                    child: innerContent,
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    if (canShowLiveStatus && controller != null) {
      return ListenableBuilder(
        listenable: controller,
        builder: (context, _) =>
            buildBubble(_resolveLiveSubAgentStatus(controller)),
      );
    }

    return buildBubble(null);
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
