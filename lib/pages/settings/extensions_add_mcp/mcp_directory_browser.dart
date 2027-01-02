import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/pages/support/elements.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/storage/mcp_directory_repository.dart';
import 'package:url_launcher/url_launcher.dart';

import 'mcp_oauth_flow_helper.dart';

/// Curated MCP server directory browser with category filtering and server
/// cards.
class McpDirectoryBrowserSection extends StatelessWidget {
  final AIEngine engine;
  final Set<String> existingUrls;
  final String currentNormalizedUrl;
  final String? selectedCategory;
  final McpDirectoryEntry? selectedEntry;
  final bool isBusy;
  final ValueChanged<String?> onCategorySelected;
  final ValueChanged<McpDirectoryEntry> onEntrySelected;

  const McpDirectoryBrowserSection({
    super.key,
    required this.engine,
    required this.existingUrls,
    required this.currentNormalizedUrl,
    required this.selectedCategory,
    required this.selectedEntry,
    required this.isBusy,
    required this.onCategorySelected,
    required this.onEntrySelected,
  });

  static McpAuthType mapDirectoryAuthType(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'bearer':
        return McpAuthType.bearer;
      case 'api_key':
      case 'apikey':
      case 'api-key':
        return McpAuthType.apiKey;
      case 'oauth':
      case 'oauth2':
        return McpAuthType.oauth;
      default:
        return McpAuthType.none;
    }
  }

  static String formatDirectoryCategory(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'Other';
    return trimmed
        .split(RegExp(r'[\s_-]+'))
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }

  static Future<void> openDirectoryHomepage(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  String _t(String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  ({String label, IconData icon}) _directoryAuthBadge(String rawAuthType) {
    switch (mapDirectoryAuthType(rawAuthType)) {
      case McpAuthType.bearer:
        return (
          label: _t("mcp_auth_bearer", "Bearer"),
          icon: Icons.vpn_key_rounded,
        );
      case McpAuthType.apiKey:
        return (
          label: _t("mcp_auth_api_key", "API Key"),
          icon: Icons.key_rounded,
        );
      case McpAuthType.oauth:
        return (
          label: _t("mcp_auth_oauth", "OAuth 2.0"),
          icon: Icons.verified_user_rounded,
        );
      case McpAuthType.none:
        return (
          label: _t("mcp_auth_none", "No Auth"),
          icon: Icons.lock_open_rounded,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = McpDirectoryRepository.instance;
    final allEntries = repo.entries;
    if (allEntries.isEmpty) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final categories = repo.categories;
    final selectedCat = selectedCategory;
    final filteredEntries = selectedCat == null
        ? allEntries
        : allEntries
            .where(
              (e) => e.category.toLowerCase() == selectedCat.toLowerCase(),
            )
            .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Category.settings(
                title: _t("mcp_directory_title", "Curated MCP Directory"),
                context: context,
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: IconButton(
                tooltip: _t("mcp_directory_refresh", "Refresh directory"),
                onPressed: (isBusy || repo.isRefreshing)
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        repo.refresh(force: true);
                      },
                icon: repo.isRefreshing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ),
          ],
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
          child: Row(
            children: [
              ChoiceChip(
                label: Text(_t("mcp_directory_cat_all", "All")),
                selected: selectedCat == null,
                onSelected: isBusy
                    ? null
                    : (selected) {
                        if (!selected) return;
                        HapticFeedback.selectionClick();
                        onCategorySelected(null);
                      },
              ),
              for (final cat in categories) ...[
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(formatDirectoryCategory(cat)),
                  selected: selectedCat != null &&
                      selectedCat.toLowerCase() == cat.toLowerCase(),
                  onSelected: isBusy
                      ? null
                      : (selected) {
                          if (!selected) return;
                          HapticFeedback.selectionClick();
                          onCategorySelected(cat);
                        },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: Column(
            children: [
              for (final entry in filteredEntries)
                _buildDirectoryEntryCard(
                  theme: theme,
                  scheme: scheme,
                  entry: entry,
                  isSelected: selectedEntry?.id == entry.id &&
                      currentNormalizedUrl ==
                          McpOAuthFlowHelper.normalizePresetUrl(entry.url),
                  isAlreadyAdded: existingUrls.contains(
                    McpOAuthFlowHelper.normalizePresetUrl(entry.url),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDirectoryEntryCard({
    required ThemeData theme,
    required ColorScheme scheme,
    required McpDirectoryEntry entry,
    required bool isSelected,
    required bool isAlreadyAdded,
  }) {
    final description = entry.localizedDescription(engine.dict.locale);
    final authBadge = _directoryAuthBadge(entry.authType);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: isSelected
            ? scheme.primaryContainer.withValues(alpha: 0.45)
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isSelected
                ? scheme.primary
                : scheme.outlineVariant.withValues(alpha: 0.5),
            width: isSelected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: isBusy ? null : () => onEntrySelected(entry),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            entry.name,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          if (entry.mention.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '@${entry.mention}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSecondaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          if (isAlreadyAdded)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.tertiaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_circle_rounded,
                                    size: 12,
                                    color: scheme.onTertiaryContainer,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _t("mcp_directory_added", "Added"),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onTertiaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (entry.homepageUrl != null)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: _t("mcp_directory_homepage", "Open homepage"),
                        onPressed: () =>
                            openDirectoryHomepage(entry.homepageUrl!),
                        icon: Icon(
                          Icons.open_in_new_rounded,
                          size: 17,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                if (description.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: entry.requiresSetup
                            ? scheme.tertiaryContainer.withValues(alpha: 0.7)
                            : scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            authBadge.icon,
                            size: 13,
                            color: entry.requiresSetup
                                ? scheme.onTertiaryContainer
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            authBadge.label,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: entry.requiresSetup
                                  ? scheme.onTertiaryContainer
                                  : scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (entry.requiresSetup)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.errorContainer.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _t("mcp_directory_setup_required", "Setup required"),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    for (final tag in entry.tags)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest
                              .withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '#$tag',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
