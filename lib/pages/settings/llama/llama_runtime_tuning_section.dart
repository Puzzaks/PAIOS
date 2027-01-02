part of '../model_llama.dart';

/// Vulkan GPU toggle/offload slider, context length, KV cache, CPU threads, and RAM reserve controls.
extension _LlamaRuntimeTuningSection on _LlamaModelSettingsPageState {
  String _kvCacheLabel(AIEngine engine, String kvType) {
    switch (kvType) {
      case 'f16':
        return engine.dict.value('gguf_kv_f16');
      case 'q8_0':
        return engine.dict.value('gguf_kv_q8');
      case 'q4_0':
        return engine.dict.value('gguf_kv_q4');
      default:
        return kvType;
    }
  }

  String _formatRamReserveLabel(int reserveMb) {
    if (reserveMb >= 1024) {
      final double gb = reserveMb / 1024.0;
      return reserveMb % 512 == 0
          ? '${gb.toStringAsFixed(1)} GB'
          : '${gb.toStringAsFixed(2)} GB';
    }
    return '$reserveMb MB';
  }

  /// Builds the runtime tuning cards for Vulkan offload, context window, KV quantization, threads, and RAM reserve.
  List<Widget> _buildRuntimeTuningControls({
    required BuildContext context,
    required AIEngine engine,
    required LlamaLocalService llama,
    required LlamaDeviceInfo? info,
    required bool showVulkanToggle,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final int rawCores = llama.deviceInfo?.cpuCores ?? 0;
    final int maxCores = (rawCores > 0 ? rawCores : 8).clamp(2, 16);
    final List<int> threadOptions = <int>[
      0,
      for (int t = 2; t <= maxCores; t += 2) t,
    ];

    return <Widget>[
      if (showVulkanToggle) ...[
        CardContents.turn(
          title: engine.dict.value("gguf_gpu_toggle"),
          subtitle: (_isAndroid && !_isX64Abi(info))
              ? engine.dict.value("gguf_gpu_toggle_desc")
              : engine.dict.value("gguf_gpu_toggle_desc_desktop"),
          action: () {
            HapticFeedback.selectionClick();
            engine.setLlamaUseGpu(!engine.llamaUseGpu);
          },
          switcher: (value) {
            HapticFeedback.selectionClick();
            engine.setLlamaUseGpu(value);
          },
          value: engine.llamaUseGpu,
        ),
        Builder(
          builder: (BuildContext context) {
            final int gpuPct =
                (_gpuLayerSliderDraft ?? engine.llamaGpuLayerPercent.toDouble())
                    .round()
                    .clamp(5, 100);
            return Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          engine.dict.value("gguf_gpu_layers_title"),
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: engine.llamaUseGpu
                              ? colorScheme.secondaryContainer
                              : colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '$gpuPct%',
                          style: textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: engine.llamaUseGpu
                                ? colorScheme.onSecondaryContainer
                                : colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    engine.dict.value("gguf_gpu_layers_desc"),
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Slider(
                    value: gpuPct.toDouble(),
                    min: 5,
                    max: 100,
                    divisions: 19,
                    label: '$gpuPct%',
                    onChanged: (double value) {
                      final int snapped =
                          ((value / 5).round() * 5).clamp(5, 100);
                      if (_gpuLayerSliderDraft?.round() != snapped) {
                        HapticFeedback.selectionClick();
                      }
                      _updateState(() {
                        _gpuLayerSliderDraft = snapped.toDouble();
                      });
                    },
                    onChangeEnd: (double value) {
                      final int snapped =
                          ((value / 5).round() * 5).clamp(5, 100);
                      _updateState(() {
                        _gpuLayerSliderDraft = null;
                      });
                      engine.setLlamaGpuLayerPercent(snapped);
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ],
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 12,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              engine.dict.value("gguf_context_size"),
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: const <int>[
                2048,
                4096,
                8192,
                16384,
                32768,
                65536,
              ].map((int ctx) {
                final bool selected = engine.llamaContextSize == ctx;
                return ChoiceChip(
                  label: Text('$ctx'),
                  selected: selected,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    engine.setLlamaContextSize(ctx);
                  },
                );
              }).toList(),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 12,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              engine.dict.value("gguf_kv_cache_title"),
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              engine.dict.value("gguf_kv_cache_desc"),
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: const <String>['f16', 'q8_0', 'q4_0']
                  .map((String kvType) {
                final bool selected = engine.llamaKvCacheType == kvType;
                return ChoiceChip(
                  label: Text(_kvCacheLabel(engine, kvType)),
                  selected: selected,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    engine.setLlamaKvCacheType(kvType);
                  },
                );
              }).toList(),
            ),
          ],
        ),
      ),
      Builder(
        builder: (BuildContext context) {
          final int reserveMb = engine.config.llamaRamReserveMb.clamp(0, 4096);
          final String reserveLabel = _formatRamReserveLabel(reserveMb);
          final bool isLowReserve = reserveMb < 1024;
          return Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        engine.dict.value("gguf_ram_reserve_title"),
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: isLowReserve
                            ? colorScheme.errorContainer
                            : colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        reserveLabel,
                        style: textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: isLowReserve
                              ? colorScheme.onErrorContainer
                              : colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${engine.dict.value("gguf_ram_reserve_desc")} ($reserveLabel)',
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                Slider(
                  key: const ValueKey<String>(
                    'gguf_ram_reserve_slider',
                  ),
                  value: reserveMb.toDouble(),
                  min: 0,
                  max: 4096,
                  divisions: 16,
                  label: reserveLabel,
                  onChanged: (double value) {
                    HapticFeedback.selectionClick();
                    engine.setLlamaRamReserveMb(value.round());
                  },
                ),
                if (isLowReserve) ...[
                  const SizedBox(height: 6),
                  Container(
                    key: const ValueKey<String>(
                      'gguf_ram_reserve_low_warning_box',
                    ),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: colorScheme.onErrorContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            engine.dict.value(
                              "gguf_ram_reserve_low_warning",
                            ),
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onErrorContainer,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 12,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              engine.dict.value("gguf_threads_title"),
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: threadOptions.map((int threads) {
                final bool selected = engine.llamaThreads == threads;
                final String label = threads == 0
                    ? engine.dict.value("gguf_threads_auto")
                    : '$threads';
                return ChoiceChip(
                  label: Text(label),
                  selected: selected,
                  onSelected: (_) {
                    HapticFeedback.selectionClick();
                    engine.setLlamaThreads(threads);
                  },
                );
              }).toList(),
            ),
          ],
        ),
      ),
    ];
  }
}
