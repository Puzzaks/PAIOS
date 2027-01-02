import 'package:flutter/material.dart';

import '../../../engine.dart';
import '../../../services/hf_gguf_service.dart';
import '../../../services/llama_local_service.dart';
import 'hf_file_row.dart';

/// Expandable Hugging Face model repository card showing metadata, popularity stats, and filtered GGUF files.
class HfRepoCard extends StatelessWidget {
  final AIEngine engine;
  final LlamaLocalService llama;
  final HfModelRepo repo;
  final bool isExpanded;
  final bool isLoadingFiles;
  final List<HfGgufFile> expandedFiles;
  final bool fitsRamOnly;
  final VoidCallback onToggleExpand;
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
  final void Function(HfGgufFile file) onDownloadFile;

  const HfRepoCard({
    super.key,
    required this.engine,
    required this.llama,
    required this.repo,
    required this.isExpanded,
    required this.isLoadingFiles,
    required this.expandedFiles,
    required this.fitsRamOnly,
    required this.onToggleExpand,
    required this.isFileDownloading,
    required this.queuedForFile,
    required this.onDownloadFile,
  });

  String _formatCount(int value) {
    if (value >= 1000000) {
      return '${(value / 1000000).toStringAsFixed(1)}M';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(1)}K';
    }
    return '$value';
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final List<String> metaParts = <String>[
      if (repo.formattedParams != null && repo.formattedParams!.isNotEmpty)
        repo.formattedParams!,
      if (repo.architecture != null && repo.architecture!.isNotEmpty)
        repo.architecture!,
      if (repo.formattedContext != null && repo.formattedContext!.isNotEmpty)
        repo.formattedContext!,
    ];
    final List<HfGgufFile> visibleFiles = fitsRamOnly
        ? expandedFiles
            .where(
              (HfGgufFile f) =>
                  llama.evaluateRamFit(
                    f.sizeBytes + (f.hasMmproj ? f.mmprojSizeBytes : 0),
                    nCtx: engine.llamaContextSize,
                    kvCacheType: engine.llamaKvCacheType,
                    ramReserveMb: engine.config.llamaRamReserveMb,
                    npuMode: engine.config.llamaUseNpu &&
                        ((llama.deviceInfo?.isTensorG6 ?? false) ||
                            (llama.deviceInfo?.isTensorG4 ?? false)),
                  ) !=
                  RamFitLevel.mayOom,
            )
            .toList()
        : expandedFiles;

    return Card(
      clipBehavior: Clip.hardEdge,
      color: colorScheme.surfaceContainer,
      elevation: 1,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggleExpand,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          repo.id,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (metaParts.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              metaParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.download_rounded,
                                  size: 14,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  _formatCount(repo.downloads),
                                  style: textTheme.labelSmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.favorite_outline_rounded,
                                  size: 14,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  _formatCount(repo.likes),
                                  style: textTheme.labelSmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                            if (repo.isMultimodal)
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
                            if (repo.gated)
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
                                      Icons.lock_outline_rounded,
                                      size: 11,
                                      color: colorScheme.onTertiaryContainer,
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      engine.dict.value('hf_gated_badge'),
                                      style: textTheme.labelSmall?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        color: colorScheme.onTertiaryContainer,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    isExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            Divider(
              height: 1,
              color: colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
            if (isLoadingFiles)
              Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        engine.dict.value('hf_loading_files'),
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else if (visibleFiles.isEmpty)
              Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  engine.dict.value('hf_no_files'),
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (int i = 0; i < visibleFiles.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: 14,
                    endIndent: 14,
                    color: colorScheme.outlineVariant.withValues(alpha: 0.35),
                  ),
                HfFileRow(
                  engine: engine,
                  llama: llama,
                  repo: repo,
                  file: visibleFiles[i],
                  isDownloading: isFileDownloading(
                    llama,
                    repo.id,
                    visibleFiles[i],
                  ),
                  queuedForFile: queuedForFile(
                    llama,
                    repo.id,
                    visibleFiles[i],
                  ),
                  onDownload: () => onDownloadFile(visibleFiles[i]),
                ),
              ],
          ],
        ],
      ),
    );
  }
}
