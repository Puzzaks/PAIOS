import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:m3x_ui/m3x_ui.dart'
    show M3xAdaptiveContentFrame, SliverPageScaffold;
import '../../engine.dart';
import '../../services/toast_service.dart';
import '../support/elements.dart';

/// Diagnostic log viewer with analytics opt-in, Demo Mode controls, verbose logging toggle, and log export/clear.
class LogsPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const LogsPage({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  LogsPageState createState() => LogsPageState();
}

class LogsPageState extends State<LogsPage> {
  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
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

  String _formatLogLine(Map message) {
    final ts = DateTime.fromMillisecondsSinceEpoch(message["time"] as int)
        .toIso8601String()
        .replaceAll("T", " ")
        .split(".")[0];
    return "$ts - ${message["thread"]} ${message["type"]}: ${message["message"]}";
  }

  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);
    final colorScheme = Theme.of(context).colorScheme;
    return Selector<
        AIEngine,
        ({
          bool analytics,
          bool isDemoMode,
          bool verboseDebugLogging,
          String locale,
        })>(
      selector: (_, engine) => (
        analytics: engine.analytics,
        isDemoMode: engine.isDemoMode,
        verboseDebugLogging: engine.verboseDebugLogging,
        locale: engine.dict.locale,
      ),
      builder: (context, _, __) {
      final engine = Provider.of<AIEngine>(context, listen: false);
      return SliverPageScaffold(
        title: engine.dict
            .value(engine.analytics ? "logs_with_analytics" : "logs_no_analytics"),
        embedded: widget.embedded,
        showBackButton:
            widget.embedded ? false : (widget.onBack != null ? true : null),
        onBack: widget.onBack,
        bottomSpacing: 0,
        actions: [
          ValueListenableBuilder<int>(
            valueListenable: engine.logger.logRevision,
            builder: (context, _, __) {
              final bool hasLogs = engine.logs.isNotEmpty;
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: _dictOrFallback(
                      engine,
                      "logs_copy_all",
                      "Copy all logs",
                    ),
                    icon: const Icon(Icons.copy_all_rounded),
                    onPressed: !hasLogs
                        ? null
                        : () async {
                            HapticFeedback.lightImpact();
                            final textLogs =
                                engine.logs.map(_formatLogLine).join('\n');
                            await Clipboard.setData(
                              ClipboardData(text: textLogs),
                            );
                            if (!context.mounted) return;
                            await showAppToast(
                              _dictOrFallback(
                                engine,
                                "logs_copied",
                                "Logs copied",
                              ),
                              context: context,
                            );
                          },
                  ),
                  IconButton(
                    tooltip: _dictOrFallback(
                      engine,
                      "logs_clear",
                      "Clear logs",
                    ),
                    icon: const Icon(Icons.delete_outline_rounded),
                    onPressed: !hasLogs
                        ? null
                        : () async {
                            HapticFeedback.lightImpact();
                            engine.logger.clearLogs();
                            if (!context.mounted) return;
                            await showAppToast(
                              _dictOrFallback(
                                engine,
                                "logs_cleared",
                                "Logs cleared",
                              ),
                              context: context,
                            );
                          },
                  ),
                ],
              );
            },
          ),
        ],
        slivers: [
          ValueListenableBuilder<int>(
            valueListenable: engine.logger.logRevision,
            builder: (context, _, __) {
              final logs = engine.logs;
              return SliverList.builder(
                itemCount: logs.length,
                itemBuilder: (context, index) {
                  final int reverseIndex = logs.length - 1 - index;
                  final Map message = logs[reverseIndex];
                  return M3xAdaptiveContentFrame(
                    key: ValueKey<String>(
                      'log_${reverseIndex}_${message["time"]}',
                    ),
                    maxWidth: 880.0,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 2,
                        horizontal: 16,
                      ),
                      child: SelectableText(
                        _formatLogLine(message),
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12.5,
                          color: message["type"] == "error"
                              ? colorScheme.error
                              : message["type"] == "warning"
                                  ? colorScheme.error.withGreen(255)
                                  : message["type"] == "debug"
                                      ? colorScheme.onSurfaceVariant
                                      : null,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
          SliverToBoxAdapter(
            child: M3xAdaptiveContentFrame(
              maxWidth: 880.0,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 40),
                child: text.info(
                  title: engine.dict.value(
                    engine.analytics ? "logs_info_analytics" : "logs_info_local",
                  ),
                  subtitle: "",
                  action: () {},
                  context: context,
                ),
              ),
            ),
          ),
        ],
        children: [
          Category.settings(
            title: engine.dict.value("analytics_title"),
            context: context,
          ),
          cards.cardGroup([
            CardContents.turn(
              title: engine.dict.value("analytics"),
              subtitle: engine.dict.value("analytics_desc"),
              action: () {
                final nextValue = !engine.analytics;
                if (nextValue) {
                  engine.startAnalytics();
                } else {
                  engine.stopAnalytics();
                }
                setState(() {
                  engine.analytics = nextValue;
                });
              },
              switcher: (value) {
                if (value) {
                  engine.startAnalytics();
                } else {
                  engine.stopAnalytics();
                }
                setState(() {
                  engine.analytics = value;
                });
              },
              value: engine.analytics,
            ),
          ]),
          Category.settings(
            title: _dictOrFallback(
              engine,
              "settings_dev_testing",
              "Developer & Testing",
            ),
            context: context,
          ),
          cards.cardGroup([
            if (!_isAndroid)
              CardContents.static(
                title: _dictOrFallback(
                  engine,
                  "desktop_demo_env_title",
                  "Desktop Demo Environment",
                ),
                subtitle: _dictOrFallback(
                  engine,
                  "desktop_demo_env_desc",
                  "Google AICore system settings are Android-only. Offline Nano v4 simulation is active on desktop.",
                ),
              ),
            CardContents.turn(
              title: _dictOrFallback(
                engine,
                "demo_mode_title",
                "Demo Mode (Lorem Ipsum Simulator)",
              ),
              subtitle: _dictOrFallback(
                engine,
                "demo_mode_desc",
                "Simulate streaming Gemini Nano v4 responses, thoughts, and tool calls offline without AICore.",
              ),
              value: engine.isDemoMode,
              action: () async {
                HapticFeedback.lightImpact();
                await engine.setDemoMode(!engine.isDemoMode);
              },
              switcher: (val) async {
                HapticFeedback.lightImpact();
                await engine.setDemoMode(val);
              },
            ),
            if (engine.isDemoMode)
              CardContents.tapIcon(
                title: engine.dict.value("demo_mode_reset"),
                subtitle: engine.dict.value("demo_mode_reset_desc"),
                icon: Icons.restore_rounded,
                colorBG: colorScheme.tertiaryContainer,
                color: colorScheme.onTertiaryContainer,
                action: () async {
                  HapticFeedback.lightImpact();
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: Text(
                        engine.dict.value("demo_mode_reset_confirm_title"),
                      ),
                      content: Text(
                        engine.dict.value("demo_mode_reset_confirm_desc"),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(dialogContext).pop(false),
                          child: Text(engine.dict.value("cancel")),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: colorScheme.error,
                            foregroundColor: colorScheme.onError,
                          ),
                          onPressed: () => Navigator.of(dialogContext).pop(true),
                          child: Text(
                            engine.dict.value("demo_mode_reset_confirm_action"),
                          ),
                        ),
                      ],
                    ),
                  );
                  if (confirmed != true || !context.mounted) return;
                  await engine.resetDemoChats();
                  if (!context.mounted) return;
                  await showAppToast(
                    engine.dict.value("demo_chats_restored"),
                    context: context,
                  );
                },
              ),
            CardContents.turn(
              title: engine.dict.value("settings_verbose_debug_title"),
              subtitle: engine.dict.value("settings_verbose_debug_desc"),
              value: engine.verboseDebugLogging,
              action: () {
                HapticFeedback.lightImpact();
                engine.setVerboseDebugLogging(!engine.verboseDebugLogging);
              },
              switcher: (val) {
                HapticFeedback.lightImpact();
                engine.setVerboseDebugLogging(val);
              },
            ),
            if (engine.verboseDebugLogging)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.speed_rounded,
                      size: 18,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        engine.dict
                            .value("settings_frame_jank_summary")
                            .replaceAll(
                              "{total}",
                              engine.frameJankMonitor.totalFrames.toString(),
                            )
                            .replaceAll(
                              "{jank}",
                              engine.frameJankMonitor.jankFrames.toString(),
                            )
                            .replaceAll(
                              "{severe}",
                              engine.frameJankMonitor.severeJankFrames
                                  .toString(),
                            )
                            .replaceAll(
                              "{worst}",
                              engine.frameJankMonitor.worstFrameMs
                                  .toStringAsFixed(1),
                            ),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              fontFamily: 'monospace',
                              color: colorScheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
          ]),
          Category.settings(
            title: engine.dict.value("logs_no_analytics"),
            context: context,
          ),
        ],
      );
      },
    );
  }
}
