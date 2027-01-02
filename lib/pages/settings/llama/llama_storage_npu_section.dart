part of '../model_llama.dart';

/// Tensor G4/G6 NPU acceleration toggle and kernel pack download/removal controls.
extension _LlamaStorageNpuSection on _LlamaModelSettingsPageState {
  /// Builds NPU acceleration switch and kernel pack management rows for supported Tensor devices.
  List<Widget> _buildNpuControls({
    required BuildContext context,
    required AIEngine engine,
    required LlamaLocalService llama,
    required bool isG6,
    required bool isNpuDevice,
    required bool kernelsInstalled,
    required bool isDownloadingKernels,
  }) {
    if (!isNpuDevice) return const <Widget>[];
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return <Widget>[
      CardContents.turn(
        title: isG6
            ? engine.dict.value("gguf_npu_toggle")
            : 'Tensor G4 NPU Acceleration (Experimental)',
        subtitle: isG6
            ? engine.dict.value("gguf_npu_toggle_desc")
            : 'Run quantized GGUF layers on Pixel 9 Tensor G4 NPU (disables Vulkan GPU).',
        action: () {
          HapticFeedback.selectionClick();
          engine.setLlamaUseNpu(!engine.llamaUseNpu);
        },
        switcher: (value) {
          HapticFeedback.selectionClick();
          engine.setLlamaUseNpu(value);
        },
        value: engine.llamaUseNpu,
      ),
      Padding(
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isG6
                            ? engine.dict.value("gguf_kernels_title")
                            : 'Tensor G4 NPU Kernels',
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        kernelsInstalled
                            ? engine.dict.value("gguf_kernels_installed")
                            : engine.dict.value("gguf_kernels_missing"),
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (isDownloadingKernels)
                  TextButton(
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      llama.cancelDownload();
                    },
                    child: Text(
                      engine.dict.value("gguf_cancel_download"),
                    ),
                  )
                else if (kernelsInstalled)
                  OutlinedButton.icon(
                    onPressed: llama.isDownloading
                        ? null
                        : () async {
                            HapticFeedback.lightImpact();
                            if (isG6) {
                              await llama.deleteG6NpuKernels();
                            } else {
                              await llama.removeG4NpuKernels();
                            }
                          },
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      size: 18,
                    ),
                    label: Text(
                      isG6
                          ? engine.dict.value("gguf_kernels_delete")
                          : 'Remove Kernels',
                    ),
                  )
                else
                  FilledButton.tonalIcon(
                    onPressed: llama.isDownloading
                        ? null
                        : () async {
                            HapticFeedback.lightImpact();
                            final ok = isG6
                                ? await llama.downloadG6NpuKernels()
                                : await llama.downloadG4NpuKernels();
                            if (!ok && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    engine.dict.value(
                                      "gguf_download_failed",
                                    ),
                                  ),
                                ),
                              );
                            }
                          },
                    icon: const Icon(
                      Icons.download_rounded,
                      size: 18,
                    ),
                    label: Text(
                      isG6
                          ? engine.dict.value("gguf_kernels_download")
                          : 'Download G4 Kernels',
                    ),
                  ),
              ],
            ),
            if (isDownloadingKernels) ...[
              const SizedBox(height: 10),
              _buildGgufDownloadCardSection(
                context,
                engine,
                llama,
                title: isG6
                    ? engine.dict.value("gguf_kernels_title")
                    : 'Tensor G4 NPU Kernels',
                nested: true,
              ),
            ],
          ],
        ),
      ),
    ];
  }
}
