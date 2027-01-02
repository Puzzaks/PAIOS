import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/hf_gguf_service.dart';
import '../../services/llama_local_service.dart';
import 'hf_explorer/hf_download_banners.dart';
import 'hf_explorer/hf_repo_card.dart';
import 'hf_explorer/hf_token_dialog.dart';

/// Hugging Face GGUF repository browser with quant/size/RAM filtering, token auth, and split-shard download tracking.
class HfExplorerPage extends StatefulWidget {
  final String? initialQuery;
  final bool embedded;

  const HfExplorerPage({super.key, this.initialQuery, this.embedded = false});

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

  LlamaLocalService? _listeningLlama;
  bool _wasDownloading = false;
  final List<HfTrackedDownload> _trackedDownloads = <HfTrackedDownload>[];
  final List<HfTrackedDownload> _failedRecoverable = <HfTrackedDownload>[];

  @override
  void initState() {
    super.initState();
    final initial = widget.initialQuery?.trim();
    if (initial != null && initial.isNotEmpty) {
      _searchController.text = initial;
    }
    _initAndSearch();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final llama = context.read<AIEngine>().llamaService;
    if (!identical(_listeningLlama, llama)) {
      _listeningLlama?.removeListener(_onLlamaChanged);
      _listeningLlama = llama;
      _wasDownloading = llama.isDownloading;
      llama.addListener(_onLlamaChanged);
    }
  }

  @override
  void dispose() {
    _listeningLlama?.removeListener(_onLlamaChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onLlamaChanged() {
    final llama = _listeningLlama;
    if (llama == null || !mounted) return;
    final bool nowDownloading = llama.isDownloading;
    if (_wasDownloading && !nowDownloading && llama.queuedDownloads.isEmpty) {
      _reconcileTrackedDownloads(llama);
    }
    _wasDownloading = nowDownloading;
  }

  void _trackDownload(String repoId, HfGgufFile file) {
    final exists = _trackedDownloads.any(
      (t) => t.repoId == repoId && t.file.filename == file.filename,
    );
    if (!exists) {
      _trackedDownloads.add(HfTrackedDownload(repoId: repoId, file: file));
    }
  }

  void _recordFailedDownload(String repoId, HfGgufFile file) {
    final exists = _failedRecoverable.any(
      (t) => t.repoId == repoId && t.file.filename == file.filename,
    );
    if (!exists) {
      _failedRecoverable.add(HfTrackedDownload(repoId: repoId, file: file));
      if (mounted) setState(() {});
    }
  }

  /// Reconciles finished download queues against local split-shard files to surface recoverable failed downloads.
  void _reconcileTrackedDownloads(LlamaLocalService llama) {
    if (_trackedDownloads.isEmpty) return;
    bool changed = false;
    final List<HfTrackedDownload> stillTracked = <HfTrackedDownload>[];
    for (final tracked in _trackedDownloads) {
      final status = HfGgufService.inspectSplitShards(
        tracked.file,
        modelsDir: llama.deviceInfo?.modelsDir,
        localModels: llama.localModels,
        repoId: tracked.repoId,
      );
      if (status.isComplete) {
        final before = _failedRecoverable.length;
        _failedRecoverable.removeWhere(
          (f) =>
              f.repoId == tracked.repoId &&
              f.file.filename == tracked.file.filename,
        );
        if (_failedRecoverable.length != before) changed = true;
      } else {
        stillTracked.add(tracked);
        final alreadyFailed = _failedRecoverable.any(
          (f) =>
              f.repoId == tracked.repoId &&
              f.file.filename == tracked.file.filename,
        );
        if (!alreadyFailed) {
          _failedRecoverable.add(tracked);
          changed = true;
        }
      }
    }
    _trackedDownloads
      ..clear()
      ..addAll(stillTracked);
    if (changed && mounted) {
      setState(() {});
    }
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

  /// Queries Hugging Face for GGUF repositories using current search, sort, parameter-size, and token filters.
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
      if (_searchController.text.trim().isNotEmpty && repos.length == 1) {
        await _loadFilesForRepo(repos.first.id);
      }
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

  /// Lists GGUF files inside `repoId` filtered by the active quantization selection.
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
    final result = await showHfTokenDialog(
      context,
      engine,
      currentToken: _hfToken,
    );
    if (result == null || !mounted) return;

    if (result.action == HfTokenDialogAction.clear) {
      await _hfService.clearToken();
      if (!mounted) return;
      setState(() => _hfToken = null);
      messenger.showSnackBar(
        SnackBar(content: Text(engine.dict.value('hf_token_cleared'))),
      );
      await _runSearch();
    } else if (result.action == HfTokenDialogAction.save) {
      await _hfService.saveToken(result.token);
      if (!mounted) return;
      setState(() => _hfToken = result.token);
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

  bool _isFileDownloading(
    LlamaLocalService llama,
    String repoId,
    HfGgufFile file,
  ) {
    if (!llama.isDownloading) return false;
    final String? activeId = llama.activeDownloadId;
    if (activeId == null || activeId.isEmpty) return false;
    if (activeId == '$repoId/${file.filename}' ||
        activeId == '$repoId:${file.filename}') {
      return true;
    }
    if (file.mmprojFilename != null &&
        (activeId == '$repoId/${file.mmprojFilename}' ||
            activeId == '$repoId:${file.mmprojFilename}' ||
            activeId.endsWith('__${file.mmprojFilename}'))) {
      return true;
    }
    return file.shardFilenames.any((String s) {
      final String base = HfGgufService.basenameOf(s);
      return activeId == '$repoId/$s' ||
          activeId == '$repoId:$s' ||
          activeId == '$repoId/$base' ||
          activeId == '$repoId:$base';
    });
  }

  List<QueuedGgufDownload> _queuedForFile(
    LlamaLocalService llama,
    String repoId,
    HfGgufFile file,
  ) {
    final Set<String> shardBases = file.shardFilenames
        .map((String s) => HfGgufService.basenameOf(s).toLowerCase())
        .toSet();
    final String lowerFile = file.filename.toLowerCase();
    final String? lowerMmproj = file.mmprojFilename?.toLowerCase();
    return llama.queuedDownloads
        .where(
          (QueuedGgufDownload q) =>
              q.repoId == repoId &&
              (q.filename.toLowerCase() == lowerFile ||
                  (lowerMmproj != null &&
                      (q.filename.toLowerCase() == lowerMmproj ||
                          q.filename
                              .toLowerCase()
                              .endsWith('__$lowerMmproj'))) ||
                  shardBases.contains(q.filename.toLowerCase())),
        )
        .toList();
  }

  Future<void> _enqueueFileDownload(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama,
    String repoId,
    HfGgufFile file,
  ) async {
    HapticFeedback.lightImpact();
    final SplitShardStatus status = HfGgufService.inspectSplitShards(
      file,
      modelsDir: llama.deviceInfo?.modelsDir,
      localModels: llama.localModels,
      repoId: repoId,
    );

    if (status.isComplete && !status.mmprojMissing) {
      await llama.refreshStatus();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(engine.dict.value('gguf_all_shards_complete')),
          ),
        );
      }
      return;
    }

    _trackDownload(repoId, file);
    _failedRecoverable.removeWhere(
      (f) => f.repoId == repoId && f.file.filename == file.filename,
    );
    if (mounted) setState(() {});

    final bool wasBusy =
        llama.isDownloading || llama.queuedDownloads.isNotEmpty;
    final bool includeMmproj = file.hasMmproj && status.mmprojMissing;
    final String baseDisplay = HfGgufService.extractSplitBaseName(file.filename);

    String? result;
    if (file.isSplit) {
      final List<String> missingPaths = status.missingShardPaths;
      final List<int> missingSizes = status.missingShardSizes;
      if (missingPaths.length > 1) {
        result = await llama.enqueueDownload(
          repoId: repoId,
          filename: file.filename,
          displayName: baseDisplay.isNotEmpty ? baseDisplay : file.filename,
          shardFilenames: missingPaths,
          shardSizes: missingSizes,
          hfToken: _hfToken,
          mmprojRepoPath: includeMmproj ? file.mmprojPath : null,
          mmprojFilename: includeMmproj ? file.mmprojFilename : null,
          mmprojSizeBytes: includeMmproj ? file.mmprojSizeBytes : 0,
        );
      } else if (missingPaths.length == 1) {
        final String onlyPath = missingPaths.first;
        final int onlySize = missingSizes.isNotEmpty ? missingSizes.first : 0;
        final String onlyFilename = HfGgufService.basenameOf(onlyPath);
        result = await llama.enqueueDownload(
          repoId: repoId,
          filename: onlyPath,
          displayName: onlyFilename,
          expectedBytes: onlySize > 0 ? onlySize : null,
          hfToken: _hfToken,
          mmprojRepoPath: includeMmproj ? file.mmprojPath : null,
          mmprojFilename: includeMmproj ? file.mmprojFilename : null,
          mmprojSizeBytes: includeMmproj ? file.mmprojSizeBytes : 0,
        );
      } else if (includeMmproj) {
        result = await llama.enqueueDownload(
          repoId: repoId,
          filename: file.mmprojPath ?? file.mmprojFilename!,
          displayName:
              '${baseDisplay.isNotEmpty ? baseDisplay : file.filename} (Vision)',
          expectedBytes: file.mmprojSizeBytes > 0 ? file.mmprojSizeBytes : null,
          hfToken: _hfToken,
        );
      }
    } else {
      result = await llama.enqueueDownload(
        repoId: repoId,
        filename: file.path.isNotEmpty ? file.path : file.filename,
        displayName: file.filename,
        expectedBytes: file.sizeBytes > 0 ? file.sizeBytes : null,
        hfToken: _hfToken,
        mmprojRepoPath: includeMmproj ? file.mmprojPath : null,
        mmprojFilename: includeMmproj ? file.mmprojFilename : null,
        mmprojSizeBytes: includeMmproj ? file.mmprojSizeBytes : 0,
      );
    }

    if (!context.mounted) return;
    if (result == null &&
        !llama.isDownloading &&
        llama.lastError != null &&
        llama.lastError!.isNotEmpty) {
      _recordFailedDownload(repoId, file);
      final String errText = llama.lastError == 'insufficient_storage'
          ? engine.dict.value('gguf_insufficient_storage')
          : engine.dict.value('gguf_download_failed');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(errText)),
      );
    } else if (file.isSplit && status.completedShards > 0) {
      final String msg = engine.dict
          .value('gguf_resuming_missing_toast')
          .replaceAll('{missing}', '${status.missingCount}')
          .replaceAll('{skipped}', '${status.completedShards}');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg)),
      );
    } else if (wasBusy) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Queued: ${file.filename}')),
      );
    }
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
          backgroundColor: widget.embedded ? Colors.transparent : null,
          appBar: AppBar(
            backgroundColor: widget.embedded ? Colors.transparent : null,
            title: Text(
              engine.dict.value('hf_search_title'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: IconButton(
                  tooltip: engine.dict.value('hf_token_title'),
                  icon: Icon(
                    hasToken ? Icons.vpn_key_rounded : Icons.vpn_key_outlined,
                    color: hasToken ? colorScheme.primary : null,
                  ),
                  onPressed: () => _showTokenDialog(context, engine),
                ),
              ),
            ],
          ),
          body: M3xAdaptiveContentFrame(
            maxWidth: 880.0,
            child: Column(
              children: [
                if (llama.isDownloading)
                  HfPinnedDownloadBanner(engine: engine, llama: llama),
                if (llama.queuedDownloads.isNotEmpty)
                  HfDownloadQueueBanner(engine: engine, llama: llama),
                if (_failedRecoverable.isNotEmpty)
                  HfFailedRecoveryBanner(
                    engine: engine,
                    llama: llama,
                    failedRecoverable: _failedRecoverable,
                    isFileDownloading: _isFileDownloading,
                    queuedForFile: _queuedForFile,
                    onRetry: (item) => _enqueueFileDownload(
                      context,
                      engine,
                      llama,
                      item.repoId,
                      item.file,
                    ),
                    onDismiss: (item) {
                      setState(() {
                        _failedRecoverable.removeWhere(
                          (f) =>
                              f.repoId == item.repoId &&
                              f.file.filename == item.file.filename,
                        );
                        _trackedDownloads.removeWhere(
                          (t) =>
                              t.repoId == item.repoId &&
                              t.file.filename == item.file.filename,
                        );
                      });
                    },
                  ),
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
                                    icon:
                                        const Icon(Icons.arrow_forward_rounded),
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
                                final repo = _results[index];
                                return HfRepoCard(
                                  engine: engine,
                                  llama: llama,
                                  repo: repo,
                                  isExpanded: _expandedRepoId == repo.id,
                                  isLoadingFiles: _isLoadingFiles,
                                  expandedFiles: _expandedFiles,
                                  fitsRamOnly: _fitsRamOnly,
                                  onToggleExpand: () => _toggleRepoExpand(repo),
                                  isFileDownloading: _isFileDownloading,
                                  queuedForFile: _queuedForFile,
                                  onDownloadFile: (file) =>
                                      _enqueueFileDownload(
                                    context,
                                    engine,
                                    llama,
                                    repo.id,
                                    file,
                                  ),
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
          ),
        );
      },
    );
  }
}
