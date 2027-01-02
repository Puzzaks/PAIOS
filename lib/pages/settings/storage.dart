import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/hf_gguf_service.dart';
import '../../services/llama_local_service.dart';
import '../support/elements.dart';
import 'hf_explorer.dart';

/// Storage management page visualizing GGUF models, NPU caches, Hive DB, and chat images with one-tap cache cleanup.
class StorageSettings extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const StorageSettings({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  State<StorageSettings> createState() => _StorageSettingsState();
}

class _StorageSettingsState extends State<StorageSettings> {
  LlamaStorageBreakdown? _breakdown;
  bool _isLoading = true;
  bool _isClearingNpuCache = false;
  bool _isClearingTempMedia = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() => _isLoading = true);
    final llama = context.read<AIEngine>().llamaService;
    try {
      await llama.refreshStatus();
      final breakdown = await llama.getStorageBreakdown();
      if (!mounted) return;
      setState(() {
        _breakdown = breakdown;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoading = false);
    }
  }

  /// Renders a proportional stacked horizontal bar breaking down on-device storage by category.
  Widget _buildStackedBar(
    BuildContext context,
    LlamaStorageBreakdown breakdown,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final int ggufBytes = breakdown.ggufModelsBytes;
    final int npuBytes =
        breakdown.npuKernelsBytes + breakdown.npuPackCacheBytes;
    final int dbBytes = breakdown.hiveDbBytes;
    final int imagesBytes = breakdown.chatImagesBytes;
    final int totalUsed = ggufBytes + npuBytes + dbBytes + imagesBytes;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        if (totalUsed <= 0 || width <= 0) {
          return Container(
            width: width,
            height: 14,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
          );
        }

        final List<(int, Color)> segments = <(int, Color)>[
          if (ggufBytes > 0) (ggufBytes, colorScheme.primary),
          if (npuBytes > 0) (npuBytes, colorScheme.tertiary),
          if (dbBytes > 0) (dbBytes, colorScheme.secondary),
          if (imagesBytes > 0) (imagesBytes, colorScheme.primaryFixedDim),
        ];

        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: width,
            height: 14,
            child: Row(
              children: segments.map(((int, Color) seg) {
                final int flex =
                    ((seg.$1 / totalUsed) * 1000).round().clamp(1, 1000);
                return Expanded(
                  flex: flex,
                  child: Container(color: seg.$2),
                );
              }).toList(),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBreakdownRow(
    BuildContext context, {
    required Color dotColor,
    required String label,
    required String sizeText,
    int? count,
    bool emphasize = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final String fullLabel =
        (count != null && count > 0) ? '$label ($count)' : label;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              fullLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (emphasize ? textTheme.titleSmall : textTheme.bodyMedium)
                  ?.copyWith(
                fontWeight: emphasize ? FontWeight.w600 : FontWeight.w500,
                color: colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            sizeText,
            style: textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: emphasize
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  /// Clears cached NPU kernel packs, refreshes storage metrics, and reports freed bytes.
  Future<void> _handleClearNpuCache(
    BuildContext context,
    AIEngine engine,
  ) async {
    if (_isClearingNpuCache) return;
    HapticFeedback.lightImpact();
    setState(() => _isClearingNpuCache = true);
    try {
      final int freed = await engine.llamaService.clearNpuPackCache();
      await _refresh();
      if (!context.mounted) return;
      final String msg = freed > 0
          ? engine.dict
              .value('storage_cleared_toast')
              .replaceAll('{size}', engine.convertSize(freed, false))
          : engine.dict.value('storage_nothing_to_clear');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted) {
        setState(() => _isClearingNpuCache = false);
      }
    }
  }

  /// Clears temporary media cache files, refreshes storage metrics, and reports freed bytes.
  Future<void> _handleClearTempMedia(
    BuildContext context,
    AIEngine engine,
  ) async {
    if (_isClearingTempMedia) return;
    HapticFeedback.lightImpact();
    setState(() => _isClearingTempMedia = true);
    try {
      final int freed = await engine.llamaService.clearTempMediaCache();
      await _refresh();
      if (!context.mounted) return;
      final String msg = freed > 0
          ? engine.dict
              .value('storage_cleared_toast')
              .replaceAll('{size}', engine.convertSize(freed, false))
          : engine.dict.value('storage_nothing_to_clear');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted) {
        setState(() => _isClearingTempMedia = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final cards = Cards(context: context);

    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        final LlamaLocalService llama = engine.llamaService;
        final LlamaStorageBreakdown? b = _breakdown;

        return RefreshIndicator(
          onRefresh: _refresh,
          child: SliverPageScaffold(
            title: engine.dict.value('storage_settings_title'),
            embedded: widget.embedded,
            showBackButton: widget.embedded
                ? false
                : (widget.onBack != null ? true : null),
            onBack: widget.onBack,
            bottomSpacing: 40,
            actions: [
              IconButton(
                tooltip: engine.dict.value('gh_refresh'),
                icon: const Icon(Icons.refresh_rounded),
                onPressed: _isLoading ? null : _refresh,
              ),
            ],
            children: [
              Category.settings(
                title: engine.dict.value('storage_breakdown_title'),
                context: context,
              ),
              cards.cardGroup([
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                  child: (_isLoading && b == null)
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: CircularProgressIndicator(),
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (b != null) ...[
                              _buildStackedBar(context, b),
                              const SizedBox(height: 14),
                              _buildBreakdownRow(
                                context,
                                dotColor: colorScheme.primary,
                                label: engine.dict.value('storage_gguf_models'),
                                sizeText:
                                    engine.convertSize(b.ggufModelsBytes, false),
                                count: b.ggufModelsCount,
                              ),
                              _buildBreakdownRow(
                                context,
                                dotColor: colorScheme.tertiary,
                                label: engine.dict.value('storage_npu_kernels'),
                                sizeText:
                                    engine.convertSize(b.npuKernelsBytes, false),
                              ),
                              _buildBreakdownRow(
                                context,
                                dotColor: colorScheme.tertiary
                                    .withValues(alpha: 0.55),
                                label: engine.dict.value('storage_npu_cache'),
                                sizeText: engine.convertSize(
                                  b.npuPackCacheBytes,
                                  false,
                                ),
                              ),
                              _buildBreakdownRow(
                                context,
                                dotColor: colorScheme.secondary,
                                label: engine.dict.value('storage_chat_db'),
                                sizeText:
                                    engine.convertSize(b.hiveDbBytes, false),
                              ),
                              _buildBreakdownRow(
                                context,
                                dotColor: colorScheme.primaryFixedDim,
                                label: engine.dict.value('storage_chat_images'),
                                sizeText:
                                    engine.convertSize(b.chatImagesBytes, false),
                                count: b.chatImagesCount,
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 6),
                                child: Divider(
                                  height: 1,
                                  color: colorScheme.outlineVariant
                                      .withValues(alpha: 0.5),
                                ),
                              ),
                              _buildBreakdownRow(
                                context,
                                dotColor: colorScheme.outline,
                                label: engine.dict.value('storage_free_space'),
                                sizeText: engine.convertSize(
                                  b.freeStorageBytes,
                                  false,
                                ),
                                emphasize: true,
                              ),
                            ],
                          ],
                        ),
                ),
              ]),
              Category.settings(
                title: engine.dict.value('storage_cleanup_title'),
                context: context,
              ),
              cards.cardGroup([
                CardContents.tapIcon(
                  title: engine.dict.value('storage_clear_npu_cache'),
                  subtitle: b != null
                      ? engine.convertSize(b.npuPackCacheBytes, false)
                      : '',
                  icon: Icons.cleaning_services_rounded,
                  colorBG: colorScheme.tertiaryContainer,
                  color: colorScheme.onTertiaryContainer,
                  trailing: _isClearingNpuCache
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                  action: () => _handleClearNpuCache(context, engine),
                ),
                CardContents.tapIcon(
                  title: engine.dict.value('storage_clear_temp_media'),
                  subtitle: '',
                  icon: Icons.delete_sweep_rounded,
                  colorBG: colorScheme.secondaryContainer,
                  color: colorScheme.onSecondaryContainer,
                  trailing: _isClearingTempMedia
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                  action: () => _handleClearTempMedia(context, engine),
                ),
              ]),
              Category.settings(
                title: engine.dict.value('gguf_installed_models'),
                context: context,
              ),
              cards.cardGroup([
                if (llama.localModels.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 14,
                    ),
                    child: Text(
                      engine.dict.value('gguf_no_models'),
                      style: textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  for (final LocalGgufModel model in llama.localModels)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  model.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      engine.convertSize(
                                        model.sizeBytes,
                                        false,
                                      ),
                                      style: textTheme.bodySmall?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    if (model.isSplit)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: model.isComplete
                                              ? colorScheme.secondaryContainer
                                              : colorScheme.errorContainer,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (!model.isComplete) ...[
                                              Icon(
                                                Icons.warning_amber_rounded,
                                                size: 12,
                                                color: colorScheme
                                                    .onErrorContainer,
                                              ),
                                              const SizedBox(width: 3),
                                            ],
                                            Text(
                                              model.isComplete
                                                  ? '${model.shardCount} parts'
                                                  : engine.dict
                                                      .value(
                                                        'gguf_incomplete_parts',
                                                      )
                                                      .replaceAll(
                                                        '{done}',
                                                        '${model.shardCount}',
                                                      )
                                                      .replaceAll(
                                                        '{total}',
                                                        '${model.expectedShardCount}',
                                                      ),
                                              style: textTheme.labelSmall
                                                  ?.copyWith(
                                                color: model.isComplete
                                                    ? colorScheme
                                                        .onSecondaryContainer
                                                    : colorScheme
                                                        .onErrorContainer,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    if (llama.isModelLoaded &&
                                        llama.loadedModelPath == model.path)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: colorScheme.primaryContainer,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                          engine.dict.value('gguf_loaded'),
                                          style: textTheme.labelSmall?.copyWith(
                                            color:
                                                colorScheme.onPrimaryContainer,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                if (model.isSplit && !model.isComplete) ...[
                                  const SizedBox(height: 8),
                                  FilledButton.tonalIcon(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                    ),
                                    onPressed: () async {
                                      HapticFeedback.lightImpact();
                                      final String query = HfGgufService
                                          .buildSearchQueryFromModelName(
                                        model.name,
                                      );
                                      await Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                          builder: (_) => HfExplorerPage(
                                            initialQuery: query,
                                          ),
                                        ),
                                      );
                                      if (mounted) {
                                        await _refresh();
                                      }
                                    },
                                    icon: const Icon(
                                      Icons.download_rounded,
                                      size: 16,
                                    ),
                                    label: Text(
                                      engine.dict.value('gguf_download_missing'),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            tooltip: engine.dict.value('gguf_delete'),
                            onPressed: llama.isLoadingModel
                                ? null
                                : () async {
                                    HapticFeedback.lightImpact();
                                    await llama.deleteLocalModel(model.path);
                                    await _refresh();
                                  },
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              color: colorScheme.error,
                            ),
                          ),
                        ],
                      ),
                    ),
              ]),
            ],
          ),
        );
      },
    );
  }
}
