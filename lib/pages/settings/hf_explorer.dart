import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/hf_gguf_service.dart';
import '../../services/llama_local_service.dart';

class HfExplorerPage extends StatefulWidget {
  const HfExplorerPage({super.key});

  @override
  State<HfExplorerPage> createState() => _HfExplorerPageState();
}

class _HfExplorerPageState extends State<HfExplorerPage> {
  final HfGgufService _hfService = HfGgufService();
  final TextEditingController _searchController = TextEditingController();

  String _sort = 'downloads';
  String _quantFilter = 'ALL';
  String _paramSizeFilter = 'ALL';
  bool _fitsRamOnly = false;
  String? _hfToken;

  bool _isSearching = false;
  bool _hasSearched = false;
  List<HfModelRepo> _results = const <HfModelRepo>[];

  String? _expandedRepoId;
  bool _isLoadingFiles = false;
  List<HfGgufFile> _expandedFiles = const <HfGgufFile>[];

  @override
  void initState() {
    super.initState();
    _initAndSearch();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _initAndSearch() async {
    try {
      final token = await _hfService.loadToken();
      if (mounted) {
        setState(() => _hfToken = token);
      }
    } catch (_) {}
    await _runSearch();
  }

  Future<void> _runSearch() async {
    if (!mounted) return;
    setState(() {
      _isSearching = true;
      _expandedRepoId = null;
      _expandedFiles = const <HfGgufFile>[];
    });
    try {
      final repos = await _hfService.searchModels(
        query: _searchController.text.trim(),
        sort: _sort,
        includeGated: _hfToken != null && _hfToken!.isNotEmpty,
        limit: 20,
        hfToken: _hfToken,
        paramSizeFilter: _paramSizeFilter,
      );
      if (!mounted) return;
      setState(() {
        _results = repos;
        _hasSearched = true;
        _isSearching = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _results = const <HfModelRepo>[];
        _hasSearched = true;
        _isSearching = false;
      });
    }
  }

  Future<void> _toggleRepoExpand(HfModelRepo repo) async {
    HapticFeedback.selectionClick();
    if (_expandedRepoId == repo.id) {
      setState(() {
        _expandedRepoId = null;
        _expandedFiles = const <HfGgufFile>[];
        _isLoadingFiles = false;
      });
      return;
    }
    await _loadFilesForRepo(repo.id);
  }

  Future<void> _loadFilesForRepo(String repoId) async {
    setState(() {
      _expandedRepoId = repoId;
      _isLoadingFiles = true;
      _expandedFiles = const <HfGgufFile>[];
    });
    try {
      final files = await _hfService.listGgufFiles(
        repoId,
        quantFilter: _quantFilter,
        hfToken: _hfToken,
      );
      if (!mounted || _expandedRepoId != repoId) return;
      setState(() {
        _expandedFiles = files;
        _isLoadingFiles = false;
      });
    } catch (_) {
      if (!mounted || _expandedRepoId != repoId) return;
      setState(() {
        _expandedFiles = const <HfGgufFile>[];
        _isLoadingFiles = false;
      });
    }
  }

  Future<void> _showTokenDialog(BuildContext context, AIEngine engine) async {
    final messenger = ScaffoldMessenger.of(context);
    final controller = TextEditingController(text: _hfToken ?? '');
    final bool hasExisting = _hfToken != null && _hfToken!.isNotEmpty;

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
    if (action == null || !mounted) return;

    if (action == 'clear' || (action == 'save' && entered.isEmpty)) {
      await _hfService.clearToken();
      if (!mounted) return;
      setState(() => _hfToken = null);
      messenger.showSnackBar(
        SnackBar(content: Text(engine.dict.value('hf_token_cleared'))),
      );
      await _runSearch();
    } else if (action == 'save') {
      await _hfService.saveToken(entered);
      if (!mounted) return;
      setState(() => _hfToken = entered);
      messenger.showSnackBar(
        SnackBar(content: Text(engine.dict.value('hf_token_saved'))),
      );
      await _runSearch();
    }
  }

  String _paramSizeLabel(AIEngine engine, String filter) {
    switch (filter) {
      case 'ALL':
        return engine.dict.value('hf_quant_all');
      case '<=2B':
        return '≤ 2B';
      case '2B-4B':
        return '2–4B';
      case '4B-9B':
        return '4–9B';
      case '9B+':
        return '9B+';
      default:
        return filter;
    }
  }

  String _formatCount(int value) {
    if (value >= 1000000) {
      return '${(value / 1000000).toStringAsFixed(1)}M';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(1)}K';
    }
    return '$value';
  }

  Widget _buildRamFitBadge(
    BuildContext context,
    AIEngine engine,
    RamFitLevel fit,
  ) {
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

  Widget _buildPinnedDownloadBanner(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama,
  ) {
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

  Widget _buildDownloadQueueBanner(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama,
  ) {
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
                          if (shardTotal > 1)
                            'part $shardIndex/$shardTotal',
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

  Widget _buildFileRow(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama,
    HfModelRepo repo,
    HfGgufFile file,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    LocalGgufModel? installed;
    for (final m in llama.localModels) {
      if (m.name == file.filename ||
          m.path.endsWith('/${file.filename}') ||
          m.path.endsWith('\\${file.filename}') ||
          (file.shardFilenames.isNotEmpty &&
              (m.path.endsWith('/${file.shardFilenames.first}') ||
                  m.path.endsWith('\\${file.shardFilenames.first}')))) {
        installed = m;
        break;
      }
    }

    final String downloadId = '${repo.id}/${file.filename}';
    final bool isDownloadingThis = llama.isDownloading &&
        (llama.activeDownloadId == downloadId ||
            llama.activeDownloadId == '${repo.id}:${file.filename}' ||
            (file.mmprojFilename != null &&
                (llama.activeDownloadId == '${repo.id}/${file.mmprojFilename}' ||
                    llama.activeDownloadId ==
                        '${repo.id}:${file.mmprojFilename}')) ||
            file.shardFilenames.any(
              (String s) =>
                  llama.activeDownloadId == '${repo.id}/$s' ||
                  llama.activeDownloadId == '${repo.id}:$s',
            ));
    final List<QueuedGgufDownload> queuedForFile = llama.queuedDownloads
        .where(
          (QueuedGgufDownload q) =>
              q.repoId == repo.id &&
              (q.filename == file.filename ||
                  (file.mmprojFilename != null &&
                      q.filename == file.mmprojFilename) ||
                  file.shardFilenames.contains(q.filename)),
        )
        .toList();
    final bool isQueuedThis = queuedForFile.isNotEmpty;
    final bool isLoadedThis = installed != null &&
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
                    if (file.isSplit)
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
                    if (isQueuedThis && !isDownloadingThis)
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
                    _buildRamFitBadge(context, engine, ramFit),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (installed != null)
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
          else if (isDownloadingThis)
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
          else
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () async {
                HapticFeedback.lightImpact();
                final bool wasBusy =
                    llama.isDownloading || llama.queuedDownloads.isNotEmpty;
                final String? result = await llama.enqueueDownload(
                  repoId: repo.id,
                  filename: file.filename,
                  displayName: file.filename,
                  expectedBytes: file.sizeBytes > 0 ? file.sizeBytes : null,
                  shardFilenames: file.shardFilenames,
                  mmprojRepoPath: file.mmprojPath,
                  mmprojFilename: file.mmprojFilename,
                  mmprojSizeBytes: file.mmprojSizeBytes,
                );
                if (!context.mounted) return;
                if (result == null &&
                    llama.lastError != null &&
                    llama.lastError!.isNotEmpty) {
                  final String errText =
                      llama.lastError == 'insufficient_storage'
                          ? engine.dict.value('gguf_insufficient_storage')
                          : engine.dict.value('gguf_download_failed');
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(errText)),
                  );
                } else if (wasBusy) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Queued: ${file.filename}')),
                  );
                }
              },
              child: Text(engine.dict.value('gguf_download')),
            ),
        ],
      ),
    );
  }

  Widget _buildRepoCard(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama,
    HfModelRepo repo,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final bool isExpanded = _expandedRepoId == repo.id;
    final List<String> metaParts = <String>[
      if (repo.formattedParams != null && repo.formattedParams!.isNotEmpty)
        repo.formattedParams!,
      if (repo.architecture != null && repo.architecture!.isNotEmpty)
        repo.architecture!,
      if (repo.formattedContext != null && repo.formattedContext!.isNotEmpty)
        repo.formattedContext!,
    ];
    final List<HfGgufFile> visibleFiles = _fitsRamOnly
        ? _expandedFiles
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
        : _expandedFiles;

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
            onTap: () => _toggleRepoExpand(repo),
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
            if (_isLoadingFiles)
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
                _buildFileRow(context, engine, llama, repo, visibleFiles[i]),
              ],
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final bool hasToken = _hfToken != null && _hfToken!.isNotEmpty;

    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        final LlamaLocalService llama = engine.llamaService;

        return Scaffold(
          appBar: AppBar(
            title: Text(
              engine.dict.value('hf_search_title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              IconButton(
                tooltip: engine.dict.value('hf_token_title'),
                icon: Icon(
                  hasToken ? Icons.vpn_key_rounded : Icons.vpn_key_outlined,
                  color: hasToken ? colorScheme.primary : null,
                ),
                onPressed: () => _showTokenDialog(context, engine),
              ),
            ],
          ),
          body: Column(
            children: [
              if (llama.isDownloading)
                _buildPinnedDownloadBanner(context, engine, llama),
              if (llama.queuedDownloads.isNotEmpty)
                _buildDownloadQueueBanner(context, engine, llama),
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextField(
                              controller: _searchController,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => _runSearch(),
                              decoration: InputDecoration(
                                hintText: engine.dict.value('hf_search_hint'),
                                prefixIcon: const Icon(Icons.search_rounded),
                                suffixIcon: IconButton(
                                  icon: const Icon(Icons.arrow_forward_rounded),
                                  onPressed: _runSearch,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                isDense: true,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: HfGgufService.quickSearchChips
                                  .map((String chip) {
                                return ActionChip(
                                  label: Text(chip),
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    _searchController.text = chip;
                                    _runSearch();
                                  },
                                );
                              }).toList(),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                ChoiceChip(
                                  label: Text(
                                    engine.dict.value('hf_sort_downloads'),
                                  ),
                                  selected: _sort == 'downloads',
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (_) {
                                    if (_sort == 'downloads') return;
                                    HapticFeedback.selectionClick();
                                    setState(() => _sort = 'downloads');
                                    _runSearch();
                                  },
                                ),
                                ChoiceChip(
                                  label: Text(
                                    engine.dict.value('hf_sort_likes'),
                                  ),
                                  selected: _sort == 'likes',
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (_) {
                                    if (_sort == 'likes') return;
                                    HapticFeedback.selectionClick();
                                    setState(() => _sort = 'likes');
                                    _runSearch();
                                  },
                                ),
                                ChoiceChip(
                                  label: Text(
                                    engine.dict.value('hf_sort_recent'),
                                  ),
                                  selected: _sort == 'lastModified',
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (_) {
                                    if (_sort == 'lastModified') return;
                                    HapticFeedback.selectionClick();
                                    setState(() => _sort = 'lastModified');
                                    _runSearch();
                                  },
                                ),
                                FilterChip(
                                  label: Text(
                                    engine.dict.value('gguf_ram_fits'),
                                  ),
                                  selected: _fitsRamOnly,
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onSelected: (bool selected) {
                                    HapticFeedback.selectionClick();
                                    setState(() => _fitsRamOnly = selected);
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: HfGgufService.paramSizeFilters
                                    .map((String sizeFilter) {
                                  final bool selected =
                                      _paramSizeFilter == sizeFilter;
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      label: Text(
                                        _paramSizeLabel(engine, sizeFilter),
                                      ),
                                      selected: selected,
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      onSelected: (_) {
                                        if (_paramSizeFilter == sizeFilter) {
                                          return;
                                        }
                                        HapticFeedback.selectionClick();
                                        setState(
                                          () => _paramSizeFilter = sizeFilter,
                                        );
                                        _runSearch();
                                      },
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: HfGgufService.quantFilters
                                    .map((String quant) {
                                  final bool selected = _quantFilter == quant;
                                  final String label = quant == 'ALL'
                                      ? engine.dict.value('hf_quant_all')
                                      : quant;
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ChoiceChip(
                                      label: Text(label),
                                      selected: selected,
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      onSelected: (_) {
                                        if (_quantFilter == quant) return;
                                        HapticFeedback.selectionClick();
                                        setState(() => _quantFilter = quant);
                                        if (_expandedRepoId != null) {
                                          _loadFilesForRepo(_expandedRepoId!);
                                        }
                                      },
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_isSearching)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: EdgeInsets.all(24),
                            child: CircularProgressIndicator(),
                          ),
                        ),
                      )
                    else if (_hasSearched && _results.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.search_off_rounded,
                                  size: 40,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  engine.dict.value('hf_no_results'),
                                  textAlign: TextAlign.center,
                                  style: textTheme.bodyMedium?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.only(bottom: 24),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (BuildContext context, int index) {
                              return _buildRepoCard(
                                context,
                                engine,
                                llama,
                                _results[index],
                              );
                            },
                            childCount: _results.length,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
