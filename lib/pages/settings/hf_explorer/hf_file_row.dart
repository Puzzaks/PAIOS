import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../engine.dart';
import '../../../services/hf_gguf_service.dart';
import '../../../services/llama_local_service.dart';

/// Color-coded pill indicating whether a GGUF file fits comfortably, tightly, or risks OOM in device RAM.
class HfRamFitBadge extends StatelessWidget {
  final AIEngine engine;
  final RamFitLevel fit;

  const HfRamFitBadge({
    super.key,
    required this.engine,
    required this.fit,
  });

  @override
  Widget build(BuildContext context) {
    if (fit == RamFitLevel.unknown) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;

    final Color bg;
    final Color fg;
    final IconData icon;
    final String label;

    switch (fit) {
      case RamFitLevel.fits:
        bg = Colors.green.withValues(alpha: 0.16);
        fg = isDark ? Colors.green.shade300 : Colors.green.shade800;
        icon = Icons.check_circle_outline_rounded;
        label = engine.dict.value('gguf_ram_fits');
        break;
      case RamFitLevel.tight:
        bg = Colors.amber.withValues(alpha: 0.2);
        fg = isDark ? Colors.amber.shade300 : Colors.amber.shade900;
        icon = Icons.warning_amber_rounded;
        label = engine.dict.value('gguf_ram_tight');
        break;
      case RamFitLevel.mayOom:
        bg = colorScheme.errorContainer;
        fg = colorScheme.onErrorContainer;
        icon = Icons.error_outline_rounded;
        label = engine.dict.value('gguf_ram_oom');
        break;
      case RamFitLevel.unknown:
        return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: fg),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Expandable-repo file row showing quantization, size, RAM fit, split-shard completion, and download/load controls.
class HfFileRow extends StatelessWidget {
  final AIEngine engine;
  final LlamaLocalService llama;
  final HfModelRepo repo;
  final HfGgufFile file;
  final bool isDownloading;
  final List<QueuedGgufDownload> queuedForFile;
  final VoidCallback onDownload;

  const HfFileRow({
    super.key,
    required this.engine,
    required this.llama,
    required this.repo,
    required this.file,
    required this.isDownloading,
    required this.queuedForFile,
    required this.onDownload,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final Set<String> fileShardBasenames = file.shardFilenames
        .map((String s) => HfGgufService.basenameOf(s).toLowerCase())
        .toSet();
    final String lowerFilename = file.filename.toLowerCase();
    LocalGgufModel? installed;
    for (final m in llama.localModels) {
      final String mPathBase = HfGgufService.basenameOf(m.path).toLowerCase();
      if (m.name.toLowerCase() == lowerFilename ||
          mPathBase == lowerFilename ||
          fileShardBasenames.contains(mPathBase) ||
          m.shardPaths.any(
            (String p) => fileShardBasenames.contains(
              HfGgufService.basenameOf(p).toLowerCase(),
            ),
          )) {
        installed = m;
        break;
      }
    }

    final SplitShardStatus splitStatus = HfGgufService.inspectSplitShards(
      file,
      modelsDir: llama.deviceInfo?.modelsDir,
      localModels: llama.localModels,
      repoId: repo.id,
    );
    final bool isIncompleteSplit = file.isSplit &&
        (splitStatus.isIncomplete ||
            (installed != null && !installed.isComplete));
    final bool isInstalledComplete = installed != null &&
        (!file.isSplit || (installed.isComplete && splitStatus.isComplete));

    final bool isQueuedThis = queuedForFile.isNotEmpty;
    final bool isLoadedThis = isInstalledComplete &&
        llama.isModelLoaded &&
        llama.loadedModelPath == installed.path;
    final int effectiveSizeBytes =
        file.sizeBytes + (file.hasMmproj ? file.mmprojSizeBytes : 0);
    final RamFitLevel ramFit = llama.evaluateRamFit(
      effectiveSizeBytes,
      nCtx: engine.llamaContextSize,
      kvCacheType: engine.llamaKvCacheType,
      ramReserveMb: engine.config.llamaRamReserveMb,
      npuMode: engine.config.llamaUseNpu &&
          ((llama.deviceInfo?.isTensorG6 ?? false) ||
              (llama.deviceInfo?.isTensorG4 ?? false)),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  file.filename,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (file.quantization.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          file.quantization,
                          style: textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                    if (file.hasMmproj)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.tertiaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.visibility_outlined,
                              size: 11,
                              color: colorScheme.onTertiaryContainer,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              'Vision',
                              style: textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: colorScheme.onTertiaryContainer,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (isIncompleteSplit)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 11,
                              color: colorScheme.onErrorContainer,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              engine.dict
                                  .value('gguf_incomplete_badge')
                                  .replaceAll(
                                    '{done}',
                                    '${splitStatus.completedShards}',
                                  )
                                  .replaceAll(
                                    '{total}',
                                    '${splitStatus.totalShards}',
                                  ),
                              style: textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: colorScheme.onErrorContainer,
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (file.isSplit)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.tertiaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${file.shardCount} parts',
                          style: textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onTertiaryContainer,
                          ),
                        ),
                      ),
                    if (file.sizeBytes > 0)
                      Text(
                        file.hasMmproj && file.mmprojSizeBytes > 0
                            ? '${engine.convertSize(file.sizeBytes, false)} + ${engine.convertSize(file.mmprojSizeBytes, false)}'
                            : engine.convertSize(file.sizeBytes, false),
                        style: textTheme.labelSmall?.copyWith(
                          color: colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (isQueuedThis && !isDownloading)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.schedule_rounded,
                              size: 11,
                              color: colorScheme.onPrimaryContainer,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              'Queued',
                              style: textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: colorScheme.onPrimaryContainer,
                              ),
                            ),
                          ],
                        ),
                      ),
                    HfRamFitBadge(engine: engine, fit: ramFit),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isInstalledComplete)
            isLoadedThis
                ? FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: null,
                    child: Text(engine.dict.value('gguf_loaded')),
                  )
                : FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: llama.isLoadingModel
                        ? null
                        : () async {
                            HapticFeedback.lightImpact();
                            final ok =
                                await engine.loadLlamaModel(installed!.path);
                            if (!ok && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    engine.dict.value('gguf_load_failed'),
                                  ),
                                ),
                              );
                            }
                          },
                    child: Text(
                      llama.isLoadingModel
                          ? engine.dict.value('gguf_loading')
                          : engine.dict.value('gguf_load'),
                    ),
                  )
          else if (isDownloading)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                llama.cancelDownload();
              },
              child: Text(engine.dict.value('gguf_cancel_download')),
            )
          else if (isQueuedThis)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                for (final QueuedGgufDownload q in queuedForFile) {
                  llama.cancelQueuedDownload(q.id);
                }
              },
              child: Text(engine.dict.value('gguf_cancel_download')),
            )
          else if (isIncompleteSplit)
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: colorScheme.errorContainer,
                foregroundColor: colorScheme.onErrorContainer,
              ),
              onPressed: onDownload,
              child: Text(
                engine.dict
                    .value('gguf_resume_missing')
                    .replaceAll('{count}', '${splitStatus.missingCount}'),
              ),
            )
          else
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: onDownload,
              child: Text(engine.dict.value('gguf_download')),
            ),
        ],
      ),
    );
  }
}
