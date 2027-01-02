import 'package:flutter/material.dart';
import 'package:geminilocal/parts/translator.dart';

/// Legacy static row builders used inside `Cards.cardGroup` (tap, icon, switch, progress, stepper, etc.).
class CardContents {
  /// Standard tappable row with optional trailing widget and split-pane `selected` highlight.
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

  /// Compact tappable row with tighter vertical padding when `subtitle` is empty.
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
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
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
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                    ),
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

  /// Tappable row with a leading circular tinted icon badge and optional `selected` highlight.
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

  /// Non-interactive informational row displaying a bold `title` and optional `subtitle`.
  static Widget static({
    required String title,
    required String subtitle,
  }) {
    final bool hasSubtitle = subtitle.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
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
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                  ),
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

  /// Progress-bar row supporting determinate (`0.0..1.0`) or indeterminate (`null` / `< 0`) state.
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

  /// Split-action row with a primary tap body and a divider-separated trailing icon button.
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

  /// Row supporting separate tap (hint/toast) and long-press (destructive confirm) callbacks.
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
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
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
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                    ),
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

  /// Toggleable switch row; disables tap interaction and dims text when `switcher` is `null`.
  static Widget turn({
    required String title,
    required String subtitle,
    required VoidCallback? action,
    required ValueChanged<bool>? switcher,
    required bool value,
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
              left: 20,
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

  /// Stepper row with decrement (`-`) and increment (`+`) icon buttons and localized tooltips.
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
        left: 20,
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
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                  ),
                ),
                if (subtitle.isNotEmpty) Text(subtitle),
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
