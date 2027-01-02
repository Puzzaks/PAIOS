part of '../model_llama.dart';

/// Installed GGUF model list, curated catalog cards, and RAM-fit badges for `LlamaModelSettingsPage`.
extension _LlamaModelCatalogSection on _LlamaModelSettingsPageState {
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

  /// Builds the Installed Models section showing active downloads, queue, and local GGUF model rows.
  List<Widget> _buildInstalledModelsSection({
    required BuildContext context,
    required AIEngine engine,
    required LlamaLocalService llama,
    required Cards cards,
    required LlamaDeviceInfo? info,
    required bool anyNpuActive,
    required bool isDownloadingOtherCustom,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return <Widget>[
      Category.settings(
        title: engine.dict.value("gguf_installed_models"),
        context: context,
      ),
      cards.cardGroup([
        if (isDownloadingOtherCustom)
          _buildGgufDownloadCardSection(context, engine, llama),
        if (llama.queuedDownloads.isNotEmpty)
          _buildQueuedDownloadsSection(context, engine, llama),
        if (llama.localModels.isEmpty &&
            !isDownloadingOtherCustom &&
            llama.queuedDownloads.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 14,
            ),
            child: Text(
              engine.dict.value("gguf_no_models"),
              style: textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (final LocalGgufModel model in llama.localModels)
            Builder(
              builder: (BuildContext context) {
                final RamFitLevel localRamFit = llama.evaluateRamFit(
                  model.sizeBytes,
                  nCtx: engine.llamaContextSize,
                  kvCacheType: engine.llamaKvCacheType,
                  ramReserveMb: engine.config.llamaRamReserveMb,
                  npuMode: anyNpuActive,
                  isG4Npu: info?.g4NpuSupported == true,
                  modelName: model.name,
                );
                return Padding(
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
                                _buildRamFitBadge(
                                  context,
                                  engine,
                                  localRamFit,
                                ),
                                if (model.hasVision)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colorScheme.tertiaryContainer,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.visibility_outlined,
                                          size: 12,
                                          color:
                                              colorScheme.onTertiaryContainer,
                                        ),
                                        const SizedBox(width: 3),
                                        Text(
                                          'Vision',
                                          style:
                                              textTheme.labelSmall?.copyWith(
                                            color:
                                                colorScheme.onTertiaryContainer,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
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
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (!model.isComplete) ...[
                                          Icon(
                                            Icons.warning_amber_rounded,
                                            size: 12,
                                            color: colorScheme.onErrorContainer,
                                          ),
                                          const SizedBox(width: 3),
                                        ],
                                        Text(
                                          model.isComplete
                                              ? '${model.shardCount} parts'
                                              : '${model.shardCount}/${model.expectedShardCount} parts · Incomplete',
                                          style:
                                              textTheme.labelSmall?.copyWith(
                                            color: model.isComplete
                                                ? colorScheme
                                                    .onSecondaryContainer
                                                : colorScheme.onErrorContainer,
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
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      engine.dict.value("gguf_loaded"),
                                      style: textTheme.labelSmall?.copyWith(
                                        color: colorScheme.onPrimaryContainer,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (llama.isModelLoaded &&
                          llama.loadedModelPath == model.path)
                        OutlinedButton(
                          onPressed: llama.isLoadingModel
                              ? null
                              : () async {
                                  HapticFeedback.lightImpact();
                                  await engine.unloadLlamaModel();
                                },
                          child: Text(engine.dict.value("gguf_unload")),
                        )
                      else
                        FilledButton.tonal(
                          onPressed: llama.isLoadingModel
                              ? null
                              : () async {
                                  HapticFeedback.lightImpact();
                                  final ok =
                                      await engine.loadLlamaModel(model.path);
                                  if (!ok && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          engine.dict.value("gguf_load_failed"),
                                        ),
                                      ),
                                    );
                                  }
                                },
                          child: Text(
                            llama.isLoadingModel
                                ? engine.dict.value("gguf_loading")
                                : engine.dict.value("gguf_load"),
                          ),
                        ),
                      IconButton(
                        tooltip: engine.dict.value("gguf_delete"),
                        onPressed: llama.isLoadingModel
                            ? null
                            : () async {
                                HapticFeedback.lightImpact();
                                await llama.deleteLocalModel(model.path);
                              },
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        CardContents.tapIcon(
          title: engine.dict.value("gguf_import_file"),
          subtitle: "",
          icon: Icons.file_open_rounded,
          colorBG: colorScheme.primaryFixedDim,
          color: colorScheme.onPrimaryFixed,
          action: () async {
            HapticFeedback.lightImpact();
            final String? importedPath = await llama.importLocalGguf();
            if (importedPath != null &&
                importedPath.isNotEmpty &&
                context.mounted) {
              final ok = await engine.loadLlamaModel(importedPath);
              if (!ok && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      engine.dict.value("gguf_load_failed"),
                    ),
                  ),
                );
              }
            }
          },
        ),
      ]),
    ];
  }

  List<Widget> _buildCuratedPresetsSection({
    required BuildContext context,
    required AIEngine engine,
    required LlamaLocalService llama,
    required Cards cards,
    required LlamaDeviceInfo? info,
    required bool anyNpuActive,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return <Widget>[
      Category.settings(
        title: engine.dict.value("gguf_presets_title"),
        context: context,
      ),
      cards.cardGroup([
        for (final CuratedGgufPreset preset in LlamaLocalService.curatedPresets)
          Builder(
            builder: (BuildContext context) {
              LocalGgufModel? installed;
              for (final m in llama.localModels) {
                if (m.name == preset.filename ||
                    m.path.endsWith('/${preset.filename}') ||
                    m.path.endsWith('\\${preset.filename}')) {
                  installed = m;
                  break;
                }
              }
              final bool isDownloadingThis =
                  llama.isDownloading && llama.activeDownloadId == preset.id;
              final bool isLoadedThis = installed != null &&
                  llama.isModelLoaded &&
                  llama.loadedModelPath == installed.path;
              final RamFitLevel ramFit = llama.evaluateRamFit(
                preset.approxBytes,
                nCtx: engine.llamaContextSize,
                kvCacheType: engine.llamaKvCacheType,
                ramReserveMb: engine.config.llamaRamReserveMb,
                npuMode: anyNpuActive,
                isG4Npu: info?.g4NpuSupported == true,
                modelName: preset.name,
              );

              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    preset.name,
                                    style: textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    preset.sizeLabel,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: colorScheme.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  _buildRamFitBadge(
                                    context,
                                    engine,
                                    ramFit,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                engine.dict.value(preset.descriptionKey),
                                style: textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (installed != null)
                          isLoadedThis
                              ? FilledButton.tonal(
                                  onPressed: null,
                                  child: Text(
                                    engine.dict.value("gguf_loaded"),
                                  ),
                                )
                              : FilledButton.tonal(
                                  onPressed: llama.isLoadingModel
                                      ? null
                                      : () async {
                                          HapticFeedback.lightImpact();
                                          final ok = await engine
                                              .loadLlamaModel(installed!.path);
                                          if (!ok && context.mounted) {
                                            ScaffoldMessenger.of(
                                              context,
                                            ).showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  engine.dict.value(
                                                    "gguf_load_failed",
                                                  ),
                                                ),
                                              ),
                                            );
                                          }
                                        },
                                  child: Text(
                                    llama.isLoadingModel
                                        ? engine.dict.value("gguf_loading")
                                        : engine.dict.value("gguf_load"),
                                  ),
                                )
                        else if (!isDownloadingThis)
                          FilledButton.tonalIcon(
                            onPressed: llama.isDownloading
                                ? null
                                : () async {
                                    HapticFeedback.lightImpact();
                                    final String? path =
                                        await llama.downloadPreset(preset);
                                    if (path == null &&
                                        context.mounted &&
                                        llama.lastError != null &&
                                        llama.lastError!.isNotEmpty) {
                                      final String errMsg = llama.lastError ==
                                              'insufficient_storage'
                                          ? engine.dict.value(
                                              "gguf_insufficient_storage",
                                            )
                                          : engine.dict.value(
                                              "gguf_download_failed",
                                            );
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(errMsg),
                                        ),
                                      );
                                    }
                                  },
                            icon: const Icon(
                              Icons.download_rounded,
                              size: 18,
                            ),
                            label: Text(
                              engine.dict.value("gguf_download"),
                            ),
                          ),
                      ],
                    ),
                    if (isDownloadingThis) ...[
                      const SizedBox(height: 10),
                      _buildGgufDownloadCardSection(
                        context,
                        engine,
                        llama,
                        title: preset.name,
                        nested: true,
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        CardContents.tapIcon(
          title: engine.dict.value("hf_search_button"),
          subtitle: engine.dict.value("hf_search_title"),
          icon: Icons.travel_explore_rounded,
          colorBG: colorScheme.primaryContainer,
          color: colorScheme.onPrimaryContainer,
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: colorScheme.onSurfaceVariant,
          ),
          action: () {
            HapticFeedback.lightImpact();
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => HfExplorerPage(
                  embedded: widget.embedded,
                ),
              ),
            );
          },
        ),
      ]),
    ];
  }
}
