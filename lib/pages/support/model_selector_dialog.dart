import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/pages/settings.dart';
import 'package:geminilocal/pages/settings/model.dart';
import 'package:geminilocal/pages/settings/model_remote_api.dart';
import 'package:geminilocal/pages/support/elements.dart';
import 'package:geminilocal/services/llama_local_service.dart';
import 'package:geminilocal/services/remote_openai_service.dart';
import 'package:geminilocal/services/toast_service.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xWindowSizeClass;
import 'package:provider/provider.dart';

String _ggufModelStem(LocalGgufModel model) {
  final String raw = model.name.trim().isNotEmpty
      ? model.name.trim()
      : model.path.split(RegExp(r'[/\\]')).last;
  if (raw.toLowerCase().endsWith('.gguf')) {
    return raw.substring(0, raw.length - 5);
  }
  return raw;
}

String _dictTemplateOrFallback(AIEngine engine, String key, String fallback) {
  final val = engine.dict.value(key);
  if (val.isEmpty ||
      val == 'Loading...' ||
      val == key ||
      val.startsWith('!!!')) {
    return fallback;
  }
  return val;
}

String _variantStatusLabel(
  AIEngine engine,
  PaiosModelVariant variant, {
  bool isDownloading = false,
  bool? isEffectivelyActive,
}) {
  final bool active = isEffectivelyActive ?? variant.isActive;
  if (active) {
    return engine.dict.value('model_selector_active');
  }
  if (isDownloading || variant.isDownloading) {
    return engine.dict.value('model_selector_downloading');
  }
  if (variant.isDownloadable) {
    return engine.dict.value('model_selector_download');
  }
  return engine.dict.value('model_selector_available');
}

Widget _buildVariantTrailing(
  BuildContext context,
  PaiosModelVariant variant, {
  bool isDownloading = false,
  bool? isEffectivelyActive,
}) {
  final colorScheme = Theme.of(context).colorScheme;
  final bool active = isEffectivelyActive ?? variant.isActive;
  if (active) {
    return Icon(Icons.radio_button_checked_rounded, color: colorScheme.primary);
  }
  if (isDownloading || variant.isDownloading) {
    return SizedBox(
      width: 20,
      height: 20,
      child: CircularProgressIndicator(
        strokeWidth: 2.2,
        color: colorScheme.primary,
      ),
    );
  }
  if (variant.isDownloadable) {
    return Icon(Icons.download_rounded, color: colorScheme.primary);
  }
  return Icon(
    Icons.radio_button_unchecked_rounded,
    color: colorScheme.onSurfaceVariant,
  );
}

Widget _buildGgufTrailing(
  BuildContext context, {
  required bool isActive,
  required bool isLoading,
}) {
  final colorScheme = Theme.of(context).colorScheme;
  if (isActive) {
    return Icon(Icons.radio_button_checked_rounded, color: colorScheme.primary);
  }
  if (isLoading) {
    return SizedBox(
      width: 20,
      height: 20,
      child: CircularProgressIndicator(
        strokeWidth: 2.2,
        color: colorScheme.primary,
      ),
    );
  }
  return Icon(
    Icons.radio_button_unchecked_rounded,
    color: colorScheme.onSurfaceVariant,
  );
}

String _formatVariantDownloadMetrics(
  AIEngine engine,
  PaiosVariantDownloadState dlState,
) {
  final String remainingSize =
      engine.convertSize(dlState.remainingBytes, false);
  final String speedText = dlState.bytesPerSec > 0
      ? engine.convertSize(dlState.bytesPerSec.round(), true)
      : '';
  if (speedText.isNotEmpty) {
    return _dictTemplateOrFallback(
      engine,
      'model_download_speed_remaining',
      '{speed} • {remaining} remaining',
    )
        .replaceAll('{speed}', speedText)
        .replaceAll('{remaining}', remainingSize);
  }
  return _dictTemplateOrFallback(
    engine,
    'model_download_remaining',
    '{remaining} remaining',
  ).replaceAll('{remaining}', remainingSize);
}

/// Renders an inline progress row for an AICore variant currently downloading in the background.
Widget _buildDownloadingVariantRow(
  BuildContext context,
  AIEngine engine,
  PaiosModelVariant variant,
  PaiosVariantDownloadState? dlState,
  String statusText,
) {
  final colorScheme = Theme.of(context).colorScheme;
  final textTheme = Theme.of(context).textTheme;
  final bool hasKnownTotal = dlState != null && dlState.totalBytes > 0;
  final double? progressValue = hasKnownTotal ? dlState.progress : null;
  final String pctText =
      hasKnownTotal ? '${(dlState.progress * 100).toStringAsFixed(0)}%' : '';
  final String metricsText =
      hasKnownTotal ? _formatVariantDownloadMetrics(engine, dlState) : '';

  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    variant.internalModelName,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                    ),
                  ),
                  Text('${variant.authorLabel} • $statusText'),
                ],
              ),
            ),
            const SizedBox(width: 12),
            _buildVariantTrailing(
              context,
              variant,
              isDownloading: true,
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: LinearProgressIndicator(value: progressValue),
        ),
        if (hasKnownTotal) ...[
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                pctText,
                style: textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  metricsText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    ),
  );
}

/// Prompts for confirmation before downloading an AICore variant over a metered or roaming network.
Future<bool> _confirmMeteredDownloadIfNeeded(
  BuildContext context,
  AIEngine engine,
) async {
  final net = await engine.getNetworkStatus();
  final bool isRoaming = net['isRoaming'] == true;
  final bool isMetered = net['isMetered'] == true;
  if (!isMetered && !isRoaming) return true;
  if (!context.mounted) return false;
  final bool? confirmed = await showDialog<bool>(
    context: context,
    builder: (confirmDialogContext) => AlertDialog(
      title: Text(engine.dict.value('metered_download_title')),
      content: Text(
        engine.dict.value(
          isRoaming
              ? 'metered_download_roaming_desc'
              : 'metered_download_desc',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(confirmDialogContext).pop(false),
          child: Text(engine.dict.value('cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(confirmDialogContext).pop(true),
          child: Text(engine.dict.value('download_anyway')),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Opens a compact Material 3 list dialog allowing users to switch between
/// available or downloadable Gemini Nano variants from [AIEngine.selectorModelVariants]
/// and installed local GGUF models from [AIEngine.llamaService].
Future<void> showModelSelectorDialog(
  BuildContext context,
  AIEngine engine, {
  bool showModelSettingsLink = false,
}) {
  if (engine.llamaService.deviceInfo == null) {
    unawaited(engine.llamaService.refreshStatus());
  }
  if (engine.remoteApiProfiles.isNotEmpty) {
    engine.syncRemoteApiPingTimer();
    unawaited(engine.pingRemoteApiNow(silent: true));
  }
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) {
      return Consumer<AIEngine>(
        builder: (consumerContext, liveEngine, _) {
          final colorScheme = Theme.of(consumerContext).colorScheme;
          final textTheme = Theme.of(consumerContext).textTheme;
          final cards = Cards(context: consumerContext);
          final List<PaiosModelVariant> switchable =
              liveEngine.selectorModelVariants;
          final bool isGgufBackend = liveEngine.isLlamaBackend;
          final bool isRemoteApiBackend = liveEngine.isRemoteApiBackend;
          final bool isGgufActive =
              isGgufBackend && liveEngine.llamaService.isModelLoaded;
          final bool isLocked =
              liveEngine.isLoading || liveEngine.llamaService.isLoadingModel;
          final List<LocalGgufModel> localGgufModels =
              liveEngine.llamaService.localModels;
          final List<RemoteApiProviderProfile> remoteProfiles =
              liveEngine.remoteApiProfiles;
          final bool showGgufSection =
              localGgufModels.isNotEmpty || isGgufBackend;
          final bool showRemoteApiSection =
              remoteProfiles.isNotEmpty || isRemoteApiBackend;

          return AlertDialog(
            contentPadding: const EdgeInsets.only(top: 10, bottom: 15),
            titlePadding: const EdgeInsets.only(top: 20, right: 20, left: 20),
            title: Text(liveEngine.dict.value('model_selector_title')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isLocked &&
                      (switchable.isNotEmpty ||
                          localGgufModels.isNotEmpty ||
                          remoteProfiles.isNotEmpty))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(15, 0, 15, 8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.lock_outline_rounded,
                              size: 18,
                              color: colorScheme.onSecondaryContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                liveEngine.dict.value(
                                  'model_selector_locked_generating',
                                ),
                                style: textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSecondaryContainer,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (switchable.isEmpty &&
                      !showGgufSection &&
                      !showRemoteApiSection)
                    cards.cardGroup([
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 14,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    liveEngine.dict.value(
                                      'model_selector_none_available',
                                    ),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    liveEngine.dict.value(
                                      'model_selector_none_available_desc',
                                    ),
                                    style: textTheme.bodySmall?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ]),
                  if (switchable.isNotEmpty)
                    AbsorbPointer(
                      absorbing: isLocked,
                      child: Opacity(
                        opacity: isLocked ? 0.55 : 1.0,
                        child: cards.cardGroup(
                          switchable.map((variant) {
                            final PaiosVariantDownloadState? dlState =
                                liveEngine.downloadStateFor(
                              variant.releaseStage,
                              variant.preference,
                            );
                            final bool isDownloading = variant.isDownloading ||
                                (dlState?.isDownloading ?? false);
                            final bool isEffectivelyActive =
                                !isGgufBackend &&
                                    !isRemoteApiBackend &&
                                    variant.isActive;
                            final String statusText = _variantStatusLabel(
                              liveEngine,
                              variant,
                              isDownloading: isDownloading,
                              isEffectivelyActive: isEffectivelyActive,
                            );
                            if (isDownloading) {
                              return _buildDownloadingVariantRow(
                                consumerContext,
                                liveEngine,
                                variant,
                                dlState,
                                statusText,
                              );
                            }
                            return CardContents.halfTap(
                              title: variant.internalModelName,
                              subtitle:
                                  '${variant.authorLabel} • $statusText',
                              trailing: _buildVariantTrailing(
                                consumerContext,
                                variant,
                                isDownloading: false,
                                isEffectivelyActive: isEffectivelyActive,
                              ),
                              action: () {
                                if (isLocked) {
                                  return;
                                }
                                HapticFeedback.lightImpact();
                                if (isEffectivelyActive) {
                                  if (dialogContext.mounted) {
                                    Navigator.of(dialogContext).pop();
                                  }
                                  return;
                                }
                                if (variant.isDownloadable) {
                                  // Download in background without switching off Model A
                                  // and keep the dialog open so progress is visible.
                                  unawaited(() async {
                                    final bool confirmed =
                                        await _confirmMeteredDownloadIfNeeded(
                                      dialogContext,
                                      liveEngine,
                                    );
                                    if (!confirmed) return;
                                    await liveEngine.downloadVariant(
                                      variant.releaseStage,
                                      variant.preference,
                                    );
                                  }());
                                  return;
                                }
                                if (dialogContext.mounted) {
                                  Navigator.of(dialogContext).pop();
                                }
                                unawaited(() async {
                                  if (liveEngine.isLlamaBackend ||
                                      liveEngine.isRemoteApiBackend) {
                                    await liveEngine
                                        .setInferenceBackend('aicore');
                                  }
                                  await liveEngine.setModelConfiguration(
                                    releaseStage: variant.releaseStage,
                                    preference: variant.preference,
                                  );
                                }());
                              },
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  if (showGgufSection) ...[
                    if (switchable.isNotEmpty) const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
                      child: Text(
                        liveEngine.dict.value('gguf_section_title'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelLarge?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (localGgufModels.isNotEmpty)
                      AbsorbPointer(
                        absorbing: isLocked,
                        child: Opacity(
                          opacity: isLocked ? 0.55 : 1.0,
                          child: cards.cardGroup(
                            localGgufModels.map((LocalGgufModel m) {
                              final bool isThisLoaded = isGgufActive &&
                                  liveEngine.llamaService.loadedModelPath ==
                                      m.path;
                              final bool isThisLoading =
                                  liveEngine.llamaService.isLoadingModel &&
                                      (liveEngine.llamaService
                                              .loadingModelPath ==
                                          m.path ||
                                          (liveEngine.llamaService
                                                  .loadingModelPath ==
                                              null &&
                                              liveEngine.llamaModelPath ==
                                                  m.path));
                              final String statusText = isThisLoaded
                                  ? liveEngine.dict.value('gguf_loaded')
                                  : isThisLoading
                                      ? liveEngine.dict.value('gguf_loading')
                                      : liveEngine.dict.value(
                                          'model_selector_available',
                                        );
                              return CardContents.halfTap(
                                title: _ggufModelStem(m),
                                subtitle:
                                    '${liveEngine.convertSize(m.sizeBytes, false)} • $statusText',
                                trailing: _buildGgufTrailing(
                                  consumerContext,
                                  isActive: isThisLoaded,
                                  isLoading: isThisLoading,
                                ),
                                action: () {
                                  if (isLocked) {
                                    return;
                                  }
                                  HapticFeedback.lightImpact();
                                  if (isThisLoaded) {
                                    if (dialogContext.mounted) {
                                      Navigator.of(dialogContext).pop();
                                    }
                                    return;
                                  }
                                  if (dialogContext.mounted) {
                                    Navigator.of(dialogContext).pop();
                                  }
                                  unawaited(
                                    liveEngine.loadLlamaModel(m.path),
                                  );
                                },
                              );
                            }).toList(),
                          ),
                        ),
                      )
                    else
                      cards.cardGroup([
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 14,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.info_outline_rounded,
                                color: colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  liveEngine.dict.value('gguf_no_models'),
                                  style: textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ]),
                  ],
                  if (showRemoteApiSection) ...[
                    if (switchable.isNotEmpty || showGgufSection)
                      const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
                      child: Text(
                        'Remote API (BYOK)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelLarge?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (remoteProfiles.isNotEmpty)
                      AbsorbPointer(
                        absorbing: isLocked,
                        child: Opacity(
                          opacity: isLocked ? 0.55 : 1.0,
                          child: cards.cardGroup(
                            remoteProfiles
                                .map((RemoteApiProviderProfile profile) {
                              final bool isThisActive = isRemoteApiBackend &&
                                  liveEngine.activeRemoteApiProfile?.id ==
                                      profile.id;
                              final String modelToUse = isThisActive
                                  ? liveEngine.activeRemoteApiModelId
                                  : (profile.defaultModel.isNotEmpty
                                      ? profile.defaultModel
                                      : (profile.cachedModels.isNotEmpty
                                          ? profile.cachedModels.first
                                          : ''));
                              final RemotePingResult? profilePing =
                                  liveEngine.remoteApiPingResultFor(profile.id) ??
                                      ((isThisActive ||
                                              remoteProfiles.length == 1)
                                          ? liveEngine.remoteApiPingResult
                                          : null);
                              final bool isUnreachable =
                                  profilePing != null && !profilePing.reachable;
                              final bool isOnline =
                                  profilePing != null && profilePing.reachable;
                              final String? pingError = profilePing?.error;
                              final String latencySuffix = (isOnline &&
                                      profilePing.latencyMs != null)
                                  ? ' • ${profilePing.latencyMs} ms'
                                  : '';
                              final String offlineStatus = (pingError != null &&
                                      pingError.trim().isNotEmpty)
                                  ? 'Unreachable — $pingError'
                                  : 'Unreachable';
                              final String statusText = isUnreachable
                                  ? offlineStatus
                                  : isThisActive
                                      ? '${liveEngine.dict.value('model_selector_active')}$latencySuffix'
                                      : (modelToUse.isNotEmpty
                                          ? '${profile.hostLabel}$latencySuffix'
                                          : 'Tap to configure model');
                              final Widget tile = CardContents.halfTap(
                                title: modelToUse.isNotEmpty
                                    ? modelToUse
                                    : profile.name,
                                subtitle: '${profile.name} • $statusText',
                                trailing: isUnreachable
                                    ? Icon(
                                        Icons.cloud_off_rounded,
                                        color: colorScheme.error,
                                      )
                                    : Icon(
                                        isThisActive
                                            ? Icons.radio_button_checked_rounded
                                            : Icons
                                                .radio_button_unchecked_rounded,
                                        color: isThisActive
                                            ? colorScheme.primary
                                            : colorScheme.onSurfaceVariant,
                                      ),
                                action: () {
                                  if (isLocked) return;
                                  HapticFeedback.lightImpact();
                                  if (isThisActive) {
                                    if (dialogContext.mounted) {
                                      Navigator.of(dialogContext).pop();
                                    }
                                    return;
                                  }
                                  if (modelToUse.isEmpty) {
                                    if (dialogContext.mounted) {
                                      Navigator.of(dialogContext).pop();
                                    }
                                    final bool isSplit =
                                        M3xWindowSizeClass.fromWidth(
                                      MediaQuery.sizeOf(context).width,
                                    ).isSplit;
                                    final bool insideSettings = context
                                            .findAncestorWidgetOfExactType<
                                                SettingsPage>() !=
                                        null;
                                    if (isSplit && !insideSettings) {
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute<void>(
                                          builder: (_) => SettingsPage(
                                            initialSection:
                                                SettingsSection.model,
                                            initialDetailSubpageBuilder: (_) =>
                                                const RemoteApiModelSettingsPage(
                                              embedded: true,
                                            ),
                                            initialDetailSubpageName:
                                                'RemoteApiModelSettingsPage',
                                          ),
                                          settings: const RouteSettings(
                                            name: 'SettingsPage',
                                          ),
                                        ),
                                      );
                                    } else {
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute<void>(
                                          builder: (_) =>
                                              RemoteApiModelSettingsPage(
                                            embedded: insideSettings && isSplit,
                                          ),
                                        ),
                                      );
                                    }
                                    return;
                                  }
                                  if (isUnreachable) {
                                    final reasonSuffix = (pingError != null &&
                                            pingError.trim().isNotEmpty)
                                        ? ' ($pingError)'
                                        : '';
                                    unawaited(
                                      showAppToast(
                                        '${profile.name} is unreachable$reasonSuffix. Check Remote API settings.',
                                        context: consumerContext,
                                      ),
                                    );
                                    return;
                                  }
                                  if (dialogContext.mounted) {
                                    Navigator.of(dialogContext).pop();
                                  }
                                  unawaited(
                                    liveEngine.selectRemoteApiModel(
                                      profile.id,
                                      modelToUse,
                                    ),
                                  );
                                },
                              );
                              return isUnreachable
                                  ? Opacity(opacity: 0.55, child: tile)
                                  : tile;
                            }).toList(),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            actions: [
              if (showModelSettingsLink)
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(dialogContext).pop();
                    final bool isSplit = M3xWindowSizeClass.fromWidth(
                      MediaQuery.sizeOf(context).width,
                    ).isSplit;
                    final bool insideSettings = context
                            .findAncestorWidgetOfExactType<SettingsPage>() !=
                        null;
                    if (isSplit && !insideSettings) {
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (context) => const SettingsPage(
                            initialSection: SettingsSection.model,
                          ),
                          settings: const RouteSettings(name: 'SettingsPage'),
                        ),
                      );
                    } else {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const ModelSettings(),
                          settings: const RouteSettings(name: 'ModelSettings'),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: Text(
                    liveEngine.dict.value('model_selector_open_settings'),
                  ),
                ),
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(liveEngine.dict.value('close')),
              ),
            ],
          );
        },
      );
    },
  );
}
