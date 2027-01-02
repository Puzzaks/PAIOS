part of '../model_llama.dart';

/// Active GGUF download progress card and queued downloads list for `LlamaModelSettingsPage`.
extension _LlamaDownloadsSection on _LlamaModelSettingsPageState {
  /// Renders an active GGUF or kernel download card with speed, ETA, progress bar, and cancel button.
  Widget _buildGgufDownloadCardSection(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama, {
    String? title,
    bool nested = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final bool hasTotal = llama.downloadTotalBytes > 0;
    final String receivedStr =
        engine.convertSize(llama.downloadReceivedBytes, false);
    final String subtitle;
    if (hasTotal) {
      final String totalStr =
          engine.convertSize(llama.downloadTotalBytes, false);
      final String pctStr =
          '${(llama.downloadProgress * 100).clamp(0, 100).toStringAsFixed(0)}%';
      subtitle = '$receivedStr / $totalStr ($pctStr)';
    } else if (llama.downloadReceivedBytes > 0) {
      subtitle = receivedStr;
    } else {
      subtitle = '';
    }

    final String speedText = llama.downloadBytesPerSec > 0
        ? engine.convertSize(llama.downloadBytesPerSec.round(), true)
        : '';
    final String etaRaw = llama.downloadEtaLabel.trim();
    final String etaText = etaRaw.isNotEmpty
        ? engine.dict.value('gguf_download_eta').replaceAll('{eta}', etaRaw)
        : '';
    final String subsubtitle = <String>[
      if (speedText.isNotEmpty) speedText,
      if (etaText.isNotEmpty) etaText,
    ].join(' • ');

    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        CardContents.progress(
          title: title ?? llama.activeDownloadName ?? '',
          subtitle: subtitle,
          subsubtitle: subsubtitle,
          progress: hasTotal ? llama.downloadProgress.clamp(0.0, 1.0) : null,
        ),
        Padding(
          padding: const EdgeInsets.only(right: 12, bottom: 6),
          child: Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                llama.cancelDownload();
              },
              icon: const Icon(Icons.close_rounded, size: 18),
              label: Text(engine.dict.value('gguf_cancel_download')),
            ),
          ),
        ),
      ],
    );

    if (!nested) return content;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
      ),
      child: content,
    );
  }

  /// Renders the list of queued GGUF/shard downloads with per-item cancel and clear-all actions.
  Widget _buildQueuedDownloadsSection(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final List<QueuedGgufDownload> queued = llama.queuedDownloads;
    if (queued.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.queue_rounded,
                size: 16,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Queued Downloads (${queued.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge?.copyWith(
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
                  ),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    llama.clearDownloadQueue();
                  },
                  child: Text(engine.dict.value('hf_token_clear')),
                ),
            ],
          ),
          const SizedBox(height: 6),
          for (final QueuedGgufDownload item in queued)
            Builder(
              builder: (BuildContext context) {
                final String rawDisplay = item.displayName;
                final String title =
                    rawDisplay.isNotEmpty ? rawDisplay : item.filename;
                final int shardTotal = item.shardTotal;
                final int shardIndex = item.shardIndex;
                final int expectedBytes = item.expectedBytes;
                final List<String> meta = <String>[
                  if (shardTotal > 1) 'part $shardIndex/$shardTotal',
                  if (expectedBytes > 0)
                    engine.convertSize(expectedBytes, false),
                ];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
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
                              style: textTheme.bodySmall?.copyWith(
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
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: engine.dict.value('gguf_cancel_download'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          llama.cancelQueuedDownload(item.id);
                        },
                        icon: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: colorScheme.onSurfaceVariant,
                        ),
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
