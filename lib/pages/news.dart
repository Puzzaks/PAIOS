import 'package:flutter/material.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:geminilocal/pages/support/platform_bridge_stub.dart'
    if (dart.library.io) 'package:geminilocal/pages/support/platform_bridge_io.dart';
import 'package:geminilocal/storage/news_repository.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'package:url_launcher/url_launcher.dart';

/// Displays localized PAIOS news and announcements with unread tracking and pull-to-refresh.
///
/// Supports both standalone navigation and embedded split-pane presentation inside `ChatsPage`.
class NewsPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onClose;

  const NewsPage({
    super.key,
    this.embedded = false,
    this.onClose,
  });

  @override
  State<NewsPage> createState() => _NewsPageState();
}

class _NewsPageState extends State<NewsPage> {
  final NewsRepository _repo = NewsRepository.instance;

  @override
  void initState() {
    super.initState();
    _repo.ensureInitialized();
  }

  String _resolveLanguage(BuildContext context) {
    final controller = maybeReadChatController(context);
    final dictLocale = controller?.dict.locale.trim();
    if (dictLocale != null && dictLocale.isNotEmpty) {
      return dictLocale;
    }
    return Localizations.maybeLocaleOf(context)?.languageCode ?? 'en';
  }

  IconData _iconForName(String name) {
    switch (name.trim().toLowerCase()) {
      case 'auto_awesome':
        return Icons.auto_awesome_rounded;
      case 'science':
        return Icons.science_rounded;
      case 'new_releases':
        return Icons.new_releases_rounded;
      case 'campaign':
        return Icons.campaign_rounded;
      case 'warning':
      case 'warning_amber':
        return Icons.warning_amber_rounded;
      case 'security':
      case 'shield':
        return Icons.shield_rounded;
      case 'bug_report':
        return Icons.bug_report_rounded;
      case 'tips_and_updates':
      case 'lightbulb':
        return Icons.tips_and_updates_rounded;
      case 'update':
      case 'system_update':
        return Icons.system_update_rounded;
      case 'celebration':
        return Icons.celebration_rounded;
      case 'groups':
      case 'forum':
        return Icons.groups_rounded;
      default:
        return Icons.campaign_outlined;
    }
  }

  String _formatCategory(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed[0].toUpperCase() + trimmed.substring(1);
  }

  String? _formatDate(DateTime? dt) {
    if (dt == null) return null;
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  Future<void> _openCta(NewsItem item) async {
    await _repo.markAsRead(item.id);
    final rawUrl = item.ctaUrl?.trim();
    if (rawUrl == null || rawUrl.isEmpty) return;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  /// Renders a single news card with read/unread styling, category/date metadata, and optional external CTA.
  Widget _buildNewsCard(
    BuildContext context,
    NewsItem item,
    String lang,
    bool isRead,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final title = item.localizedTitle(lang);
    final body = item.localizedBody(lang);
    final ctaLabel = item.localizedCtaLabel(lang);
    final hasCta = item.ctaUrl != null && item.ctaUrl!.trim().isNotEmpty;
    final categoryLabel = _formatCategory(item.category);
    final dateLabel = _formatDate(item.startsAt);

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: isRead
          ? scheme.surfaceContainerLow
          : scheme.secondaryContainer.withValues(alpha: 0.45),
      clipBehavior: Clip.hardEdge,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: isRead
              ? scheme.outlineVariant.withValues(alpha: 0.45)
              : scheme.primary.withValues(alpha: 0.35),
        ),
      ),
      child: InkWell(
        onTap: () => _repo.markAsRead(item.id),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: isRead
                          ? scheme.surfaceContainerHighest
                          : scheme.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      _iconForName(item.icon),
                      color: isRead ? scheme.onSurfaceVariant : scheme.primary,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (!isRead) ...[
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: scheme.primary,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            if (categoryLabel.isNotEmpty)
                              Text(
                                categoryLabel,
                                style: textTheme.labelSmall?.copyWith(
                                  color: isRead
                                      ? scheme.onSurfaceVariant
                                      : scheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            if (categoryLabel.isNotEmpty && dateLabel != null)
                              Text(
                                ' • ',
                                style: textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            if (dateLabel != null)
                              Text(
                                dateLabel,
                                style: textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          title,
                          style: textTheme.titleMedium?.copyWith(
                            fontWeight:
                                isRead ? FontWeight.w600 : FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (body.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  body,
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
              ],
              if (hasCta) ...[
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: isRead
                      ? OutlinedButton.icon(
                          onPressed: () => _openCta(item),
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: Text(
                            ctaLabel.isNotEmpty ? ctaLabel : 'Learn more',
                          ),
                        )
                      : FilledButton.tonalIcon(
                          onPressed: () => _openCta(item),
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: Text(
                            ctaLabel.isNotEmpty ? ctaLabel : 'Learn more',
                          ),
                        ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 96),
      children: [
        Icon(
          Icons.campaign_outlined,
          size: 64,
          color: scheme.outline,
        ),
        const SizedBox(height: 16),
        Text(
          'No news right now',
          style: textTheme.titleMedium?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          'Pull down to check for updates.',
          style: textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final lang = _resolveLanguage(context);

    return ListenableBuilder(
      listenable: _repo,
      builder: (BuildContext context, Widget? _) {
        final items = _repo.items;
        final unreadCount = _repo.unreadCount;

        return Scaffold(
          key: widget.embedded
              ? const ValueKey<String>('embedded_news_scaffold')
              : null,
          backgroundColor: widget.embedded ? Colors.transparent : null,
          appBar: AppBar(
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            backgroundColor: widget.embedded ? Colors.transparent : null,
            automaticallyImplyLeading: !widget.embedded,
            leading: widget.embedded && widget.onClose != null
                ? Padding(
                    padding: const EdgeInsets.only(left: 5),
                    child: IconButton(
                      key: const ValueKey<String>('news_close_btn'),
                      tooltip:
                          MaterialLocalizations.of(context).closeButtonTooltip,
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  )
                : null,
            title: const Text('News & Updates'),
            actions: [
              if (unreadCount > 0)
                IconButton(
                  tooltip: 'Mark all read',
                  onPressed: () => _repo.markAllAsRead(),
                  icon: const Icon(Icons.done_all_rounded),
                ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _repo.isRefreshing
                    ? null
                    : () => _repo.refresh(force: true),
                icon: _repo.isRefreshing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          body: PaiosMotionBlur(
            child: M3xAdaptiveContentFrame(
              maxWidth: 820,
              child: RefreshIndicator(
                onRefresh: () => _repo.refresh(force: true),
                child: items.isEmpty
                    ? _buildEmptyState(context)
                    : ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 12),
                        itemBuilder: (BuildContext context, int index) {
                          final item = items[index];
                          return _buildNewsCard(
                            context,
                            item,
                            lang,
                            _repo.isRead(item.id),
                          );
                        },
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}
