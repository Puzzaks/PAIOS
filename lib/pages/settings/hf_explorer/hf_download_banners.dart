import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../engine.dart';
import '../../../services/hf_gguf_service.dart';
import '../../../services/llama_local_service.dart';

/// Tracks a Hugging Face repo + GGUF file pair across active downloads and post-queue failure reconciliation.
class HfTrackedDownload {
  final String repoId;
  final HfGgufFile file;

  const HfTrackedDownload({
    required this.repoId,
    required this.file,
  });
}

/// Pinned progress banner displaying active GGUF download percentage, speed, ETA, and cancel action.
class HfPinnedDownloadBanner extends StatelessWidget {
  final AIEngine engine;
  final LlamaLocalService llama;

  const HfPinnedDownloadBanner({
    super.key,
    required this.engine,
    required this.llama,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final bool hasTotal = llama.downloadTotalBytes > 0;
    final String pctText = hasTotal
        ? '${(llama.downloadProgress * 100).clamp(0, 100).toStringAsFixed(0)}%'
        : '';
    final String speedText = llama.downloadBytesPerSec > 0
        ? engine.convertSize(llama.downloadBytesPerSec.round(), true)
        : '';
    final String remainingSize =
        engine.convertSize(llama.downloadRemainingBytes, false);
    final String etaRaw = llama.downloadEtaLabel.trim();
    final String etaText = etaRaw.isNotEmpty
        ? engine.dict.value('gguf_download_eta').replaceAll('{eta}', etaRaw)
        : '';
    final String baseMetrics;
    if (hasTotal) {
      baseMetrics = speedText.isNotEmpty
          ? engine.dict
              .value('model_download_speed_remaining')
              .replaceAll('{speed}', speedText)
              .replaceAll('{remaining}', remainingSize)
          : engine.dict
              .value('model_download_remaining')
              .replaceAll('{remaining}', remainingSize);
    } else if (speedText.isNotEmpty) {
      baseMetrics =
          '${engine.convertSize(llama.downloadReceivedBytes, false)} • $speedText';
    } else if (llama.downloadReceivedBytes > 0) {
      baseMetrics = engine.convertSize(llama.downloadReceivedBytes, false);
    } else {
      baseMetrics = '';
    }
    final String metricsText = <String>[
      if (baseMetrics.isNotEmpty) baseMetrics,
      if (etaText.isNotEmpty) etaText,
    ].join(' • ');

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  llama.activeDownloadName ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              if (pctText.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  pctText,
                  style: textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.primary,
                  ),
                ),
              ],
              const SizedBox(width: 6),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () {
                  HapticFeedback.lightImpact();
                  llama.cancelDownload();
                },
                child: Text(engine.dict.value('gguf_cancel_download')),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: hasTotal ? llama.downloadProgress.clamp(0.0, 1.0) : null,
              minHeight: 4,
            ),
          ),
          if (metricsText.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              metricsText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Collapsible banner listing queued GGUF downloads waiting behind the active transfer.
class HfDownloadQueueBanner extends StatelessWidget {
  final AIEngine engine;
  final LlamaLocalService llama;

  const HfDownloadQueueBanner({
    super.key,
    required this.engine,
    required this.llama,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final List<QueuedGgufDownload> queued = llama.queuedDownloads;
    if (queued.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.queue_rounded,
                size: 15,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Download Queue (${queued.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              if (queued.length > 1)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    llama.clearDownloadQueue();
                  },
                  child: Text(engine.dict.value('hf_token_clear')),
                ),
            ],
          ),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 132),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final QueuedGgufDownload item in queued)
                    Builder(
                      builder: (BuildContext context) {
                        final String rawDisplay = item.displayName;
                        final String title = rawDisplay.isNotEmpty
                            ? rawDisplay
                            : item.filename;
                        final int shardTotal = item.shardTotal;
                        final int shardIndex = item.shardIndex;
                        final int expectedBytes = item.expectedBytes;
                        final List<String> meta = <String>[
                          if (shardTotal > 1) 'part $shardIndex/$shardTotal',
                          if (expectedBytes > 0)
                            engine.convertSize(expectedBytes, false),
                        ];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.labelSmall?.copyWith(
                                        fontWeight: FontWeight.w500,
                                        color: colorScheme.onSurface,
                                      ),
                                    ),
                                    if (meta.isNotEmpty)
                                      Text(
                                        meta.join(' • '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: textTheme.labelSmall?.copyWith(
                                          fontSize: 11,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.close_rounded, size: 16),
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 28,
                                  minHeight: 28,
                                ),
                                tooltip:
                                    engine.dict.value('gguf_cancel_download'),
                                onPressed: () {
                                  HapticFeedback.lightImpact();
                                  llama.cancelQueuedDownload(item.id);
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class HfFailedRecoveryBanner extends StatelessWidget {
  final AIEngine engine;
  final LlamaLocalService llama;
  final List<HfTrackedDownload> failedRecoverable;
  final bool Function(
    LlamaLocalService llama,
    String repoId,
    HfGgufFile file,
  ) isFileDownloading;
  final List<QueuedGgufDownload> Function(
    LlamaLocalService llama,
    String repoId,
    HfGgufFile file,
  ) queuedForFile;
  final void Function(HfTrackedDownload item) onRetry;
  final void Function(HfTrackedDownload item) onDismiss;

  const HfFailedRecoveryBanner({
    super.key,
    required this.engine,
    required this.llama,
    required this.failedRecoverable,
    required this.isFileDownloading,
    required this.queuedForFile,
    required this.onRetry,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final List<HfTrackedDownload> recoverable = failedRecoverable.where((t) {
      final status = HfGgufService.inspectSplitShards(
        t.file,
        modelsDir: llama.deviceInfo?.modelsDir,
        localModels: llama.localModels,
        repoId: t.repoId,
      );
      if (status.isComplete) return false;
      final bool isActive = isFileDownloading(llama, t.repoId, t.file) ||
          queuedForFile(llama, t.repoId, t.file).isNotEmpty;
      return !isActive;
    }).toList();

    if (recoverable.isEmpty) return const SizedBox.shrink();

    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: colorScheme.errorContainer.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final HfTrackedDownload item in recoverable)
            Builder(
              builder: (BuildContext context) {
                final status = HfGgufService.inspectSplitShards(
                  item.file,
                  modelsDir: llama.deviceInfo?.modelsDir,
                  localModels: llama.localModels,
                  repoId: item.repoId,
                );
                final String subtitle = item.file.isSplit && status.isIncomplete
                    ? engine.dict
                        .value('gguf_incomplete_badge')
                        .replaceAll('{done}', '${status.completedShards}')
                        .replaceAll('{total}', '${status.totalShards}')
                    : engine.dict.value('gguf_download_interrupted');
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: colorScheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item.file.filename,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: colorScheme.onErrorContainer,
                              ),
                            ),
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelSmall?.copyWith(
                                color: colorScheme.onErrorContainer,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        onPressed: () => onRetry(item),
                        child: Text(
                          item.file.isSplit && status.isIncomplete
                              ? engine.dict
                                  .value('gguf_resume_missing')
                                  .replaceAll('{count}', '${status.missingCount}')
                              : engine.dict.value('gguf_retry_failed'),
                        ),
                      ),
                      IconButton(
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: colorScheme.onErrorContainer,
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        onPressed: () => onDismiss(item),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
