import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../engine.dart';
import '../../parts/translator.dart';
import '../../services/doc_service.dart';
import '../support/elements.dart' show formatTimeAgo;

/// In-App Multi-Page Documentation Explorer & Technical Reference for PAIOS Wiki and Google ML Kit GenAI / AICore.
/// Supports 3-Tier SWR caching, instant offline availability, cross-page live search,
/// category switching (PAIOS Wiki vs ML Kit GenAI), and an animated persistent TOC & Guides sidebar on wide windows (`>= 840dp`).
class DocExplorerPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;
  final String? initialCategory;
  final String? initialDocId;

  const DocExplorerPage({
    super.key,
    this.embedded = false,
    this.onBack,
    this.initialCategory,
    this.initialDocId,
  });

  /// Navigates directly to [DocExplorerPage].
  static Future<void> open(
    BuildContext context, {
    String? initialCategory,
    String? initialDocId,
  }) {
    return Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => DocExplorerPage(
          initialCategory: initialCategory,
          initialDocId: initialDocId,
        ),
        settings: const RouteSettings(name: 'DocExplorerPage'),
      ),
    );
  }

  /// Convenience [Route] factory.
  static Route<void> route({
    String? initialCategory,
    String? initialDocId,
  }) {
    return MaterialPageRoute(
      builder: (context) => DocExplorerPage(
        initialCategory: initialCategory,
        initialDocId: initialDocId,
      ),
      settings: const RouteSettings(name: 'DocExplorerPage'),
    );
  }

  @override
  State<DocExplorerPage> createState() => _DocExplorerPageState();
}

class _DocExplorerPageState extends State<DocExplorerPage> {
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollCtrl = ScrollController();
  final Map<String, GlobalKey> _sectionKeys = {};

  String _searchQuery = '';
  bool _isSearchOpen = false;
  String _selectedCategory = DocService.categoryPaiosWiki;
  int? _activeChipIndex;
  bool _isLoading = false;

  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(_onSearchChanged);
    if (DocService.instance.isLoaded) {
      _applyInitialSelection();
    } else {
      _initDocs();
    }
    DocService.instance.addListener(_onDocServiceChanged);
  }

  void _applyInitialSelection() {
    final docService = DocService.instance;
    if (widget.initialDocId != null) {
      docService.selectPage(widget.initialDocId!);
    } else if (widget.initialCategory != null) {
      docService.selectCategory(widget.initialCategory!);
    }
    _selectedCategory = docService.selectedCategory;
    _ensureSectionKeys();
  }

  @override
  void dispose() {
    DocService.instance.removeListener(_onDocServiceChanged);
    _searchCtrl.removeListener(_onSearchChanged);
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onDocServiceChanged() {
    if (mounted) {
      final current = DocService.instance.currentPage;
      if (current != null && current.category != _selectedCategory) {
        _selectedCategory = current.category;
      }
      _ensureSectionKeys();
      setState(() {});
    }
  }

  Future<void> _initDocs() async {
    final docService = DocService.instance;
    if (!docService.isLoaded) {
      setState(() => _isLoading = true);
      await docService.initialize();
    }
    _applyInitialSelection();
    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  void _ensureSectionKeys() {
    final page = DocService.instance.currentPage;
    if (page != null) {
      for (final section in page.sections) {
        _sectionKeys.putIfAbsent('${page.id}_${section.id}', () => GlobalKey());
      }
    }
  }

  void _onSearchChanged() {
    final query = _searchCtrl.text.trim();
    if (query == _searchQuery) return;
    setState(() {
      _searchQuery = query;
      _activeChipIndex = null;
    });
  }

  void _openSearch() {
    HapticFeedback.lightImpact();
    setState(() => _isSearchOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isSearchOpen) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void _closeSearch() {
    HapticFeedback.lightImpact();
    _searchCtrl.clear();
    _searchFocusNode.unfocus();
    setState(() {
      _isSearchOpen = false;
      _searchQuery = '';
      _activeChipIndex = null;
    });
  }

  String _cleanSectionTitle(String title) {
    return title.replaceAll('`', '').trim();
  }

  Future<void> _onRefreshTapped(DocPage page) async {
    final docService = DocService.instance;
    if (docService.isSyncing) return;
    final engine = Provider.of<AIEngine>(context, listen: false);
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          engine.dict.value("docs_refreshing_toast").replaceAll("%s", page.title),
        ),
        duration: const Duration(milliseconds: 1000),
      ),
    );
    final success = await docService.refreshDoc(page.id);
    if (mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      final successMsg = page.category == DocService.categoryPaiosWiki
          ? (engine.dict.value("docs_synced").isNotEmpty
              ? '${engine.dict.value("docs_synced")} • ${page.title}'
              : 'Synced • ${page.title}')
          : engine.dict.value("docs_updated_remote");
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            success
                ? successMsg
                : engine.dict.value("docs_using_offline").replaceAll("%s", page.title),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  void _selectCategory(DocService docService, String category) {
    if (_selectedCategory == category &&
        docService.currentPage?.category == category) {
      return;
    }
    HapticFeedback.lightImpact();
    _selectedCategory = category;
    docService.selectCategory(category);
    _activeChipIndex = null;
    _ensureSectionKeys();
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
    setState(() {});
  }

  void _selectDocPage(DocService docService, DocPage page) {
    HapticFeedback.lightImpact();
    _selectedCategory = page.category;
    docService.selectPage(page.id);
    _activeChipIndex = null;
    _ensureSectionKeys();
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// Handles markdown link taps, opening matching PAIOS Wiki / doc pages in-app
  /// before falling back to external browser launch.
  Future<void> _handleLinkTap(String? href) async {
    if (href == null || href.trim().isEmpty) return;
    final trimmed = href.trim();
    final docService = DocService.instance;
    final normalized = trimmed.split('#').first;

    for (final page in docService.allPages) {
      final official = page.officialUrl ?? '';
      final slug = official.isNotEmpty ? official.split('/').last : '';
      if (normalized == official ||
          (slug.isNotEmpty &&
              (normalized == slug ||
                  normalized.endsWith('/wiki/$slug') ||
                  normalized.endsWith('/$slug.md')))) {
        if (_searchQuery.isNotEmpty || _isSearchOpen) {
          _closeSearch();
        }
        _selectDocPage(docService, page);
        return;
      }
    }

    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
    }
  }

  String _categoryLabel(AIEngine engine, String category) {
    if (category == DocService.categoryPaiosWiki) {
      return 'PAIOS';
    }
    return 'ML Kit';
  }

  Widget _buildCategorySwitcher(
    BuildContext context,
    AIEngine engine,
    DocService docService, {
    bool compact = false,
  }) {
    final categories = docService.categories;
    if (categories.length < 2) return const SizedBox.shrink();
    final activeCategory = categories.contains(_selectedCategory)
        ? _selectedCategory
        : categories.first;

    return SegmentedButton<String>(
      showSelectedIcon: false,
      style: ButtonStyle(
        visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
        ),
        textStyle: WidgetStatePropertyAll(
          Theme.of(context).textTheme.labelMedium,
        ),
      ),
      segments: categories
          .map(
            (cat) => ButtonSegment<String>(
              value: cat,
              icon: Icon(
                cat == DocService.categoryPaiosWiki
                    ? Icons.menu_book_rounded
                    : Icons.memory_rounded,
                size: 16,
              ),
              label: Text(
                _categoryLabel(engine, cat),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
          .toList(),
      selected: {activeCategory},
      onSelectionChanged: (selection) {
        if (selection.isNotEmpty) {
          _selectCategory(docService, selection.first);
        }
      },
    );
  }

  void _scrollToSection(int index, String keyId) {
    HapticFeedback.lightImpact();
    setState(() => _activeChipIndex = index);
    final key = _sectionKeys[keyId];
    if (key?.currentContext != null) {
      Scrollable.ensureVisible(
        key!.currentContext!,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOutCubic,
        alignment: 0.05,
      );
    }
  }

  String _formatTime(DateTime dt, Dictionary? dict) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) {
      return dict != null ? dict.value("just_now") : 'just now';
    }
    if (diff.inHours < 1) {
      return formatTimeAgo(dt, dict);
    }
    if (diff.inDays < 1) {
      final h = dt.hour.toString().padLeft(2, '0');
      final m = dt.minute.toString().padLeft(2, '0');
      return '$h:$m';
    }
    return '${dt.month}/${dt.day}';
  }

  IconData _getPageIcon(String iconName) {
    switch (iconName) {
      case 'home':
        return Icons.home_rounded;
      case 'help':
        return Icons.help_outline_rounded;
      case 'memory':
        return Icons.memory_rounded;
      case 'architecture':
        return Icons.account_tree_rounded;
      case 'assistant':
        return Icons.assistant_rounded;
      case 'extension':
        return Icons.extension_rounded;
      case 'hub':
        return Icons.hub_rounded;
      case 'build':
        return Icons.build_rounded;
      case 'dns':
        return Icons.dns_rounded;
      case 'menu_book':
        return Icons.menu_book_rounded;
      case 'code':
        return Icons.code_rounded;
      case 'roadmap':
        return Icons.timeline_rounded;
      case 'devices':
        return Icons.devices_rounded;
      case 'science':
        return Icons.science_rounded;
      case 'smart_toy':
        return Icons.smart_toy_rounded;
      case 'record_voice_over':
        return Icons.record_voice_over_rounded;
      case 'terminal':
        return Icons.terminal_rounded;
      case 'data_object':
        return Icons.data_object_rounded;
      case 'translate':
        return Icons.translate_rounded;
      case 'auto_stories':
        return Icons.auto_stories_rounded;
      default:
        return Icons.article_rounded;
    }
  }

  IconData _getSectionIcon(String id) {
    final lower = id.toLowerCase();
    if (lower.contains('device') || lower.contains('hardware')) {
      return Icons.devices_rounded;
    }
    if (lower.contains('aicore') ||
        lower.contains('prerequisite') ||
        lower.contains('beta')) {
      return Icons.memory_rounded;
    }
    if (lower.contains('prompt') ||
        lower.contains('instruction') ||
        lower.contains('model')) {
      return Icons.terminal_rounded;
    }
    if (lower.contains('token') ||
        lower.contains('quota') ||
        lower.contains('limit')) {
      return Icons.data_usage_rounded;
    }
    if (lower.contains('error') || lower.contains('troubleshoot')) {
      return Icons.bug_report_rounded;
    }
    if (lower.contains('vision') || lower.contains('multimodal')) {
      return Icons.visibility_rounded;
    }
    if (lower.contains('agent') || lower.contains('workflow')) {
      return Icons.smart_toy_rounded;
    }
    if (lower.contains('speech') ||
        lower.contains('voice') ||
        lower.contains('tts')) {
      return Icons.record_voice_over_rounded;
    }
    if (lower.contains('struct') ||
        lower.contains('schema') ||
        lower.contains('json')) {
      return Icons.data_object_rounded;
    }
    if (lower.contains('translat')) return Icons.translate_rounded;
    if (lower.contains('summar') || lower.contains('rewrit')) {
      return Icons.auto_stories_rounded;
    }
    return Icons.article_rounded;
  }

  Widget _buildSyncStatusPill(
    BuildContext context,
    AIEngine engine,
    DocService docService,
    DocPage currentPage,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: docService.isSyncing ? null : () => _onRefreshTapped(currentPage),
        child: Tooltip(
          message: engine.dict.value("docs_tap_to_refresh"),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: currentPage.isOfflineFallback
                  ? colorScheme.surfaceContainerHighest
                  : colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: currentPage.isOfflineFallback
                    ? colorScheme.outlineVariant
                    : colorScheme.primary.withValues(alpha: 0.3),
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (docService.isSyncing)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: SizedBox(
                      width: 11,
                      height: 11,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: currentPage.isOfflineFallback
                            ? colorScheme.onSurfaceVariant
                            : colorScheme.onPrimaryContainer,
                      ),
                    ),
                  )
                else
                  Icon(
                    currentPage.isOfflineFallback
                        ? Icons.cloud_off_rounded
                        : Icons.cloud_done_rounded,
                    size: 13,
                    color: currentPage.isOfflineFallback
                        ? colorScheme.onSurfaceVariant
                        : colorScheme.onPrimaryContainer,
                  ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    currentPage.isOfflineFallback
                        ? (engine.dict.value("docs_bundled_offline").isNotEmpty
                            ? '${engine.dict.value("docs_bundled_offline")} ↻'
                            : 'Bundled Offline ↻')
                        : (engine.dict.value("docs_synced").isNotEmpty
                            ? '${engine.dict.value("docs_synced")}${currentPage.lastUpdated != null ? " • ${_formatTime(currentPage.lastUpdated!, engine.dict)}" : ""}'
                            : 'Synced${currentPage.lastUpdated != null ? " • ${_formatTime(currentPage.lastUpdated!, engine.dict)}" : ""}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: currentPage.isOfflineFallback
                          ? colorScheme.onSurfaceVariant
                          : colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWideTocSidebar(
    BuildContext context,
    AIEngine engine,
    DocService docService,
    DocPage? currentPage,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final visiblePages = docService.pagesForCategory(_selectedCategory);

    return Container(
      key: const ValueKey<String>('docs_wide_toc_sidebar'),
      color: colorScheme.surfaceContainerLow,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 24),
        children: [
          if (currentPage != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: _buildSyncStatusPill(context, engine, docService, currentPage),
            ),
          ],
          if (docService.categories.length > 1) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              child: _buildCategorySwitcher(
                context,
                engine,
                docService,
                compact: true,
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Text(
              engine.dict.value("docs_guides_categories"),
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          for (final page in visiblePages) ...[
            Builder(
              builder: (context) {
                final bool isSelected = page.id == docService.selectedPageId;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Material(
                    color: isSelected
                        ? colorScheme.secondaryContainer
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(14),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _selectDocPage(docService, page),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _getPageIcon(page.icon),
                              size: 18,
                              color: isSelected
                                  ? colorScheme.onSecondaryContainer
                                  : colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                page.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? colorScheme.onSecondaryContainer
                                      : colorScheme.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
          if (_searchQuery.isEmpty &&
              currentPage != null &&
              currentPage.sections.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Divider(height: 1),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Text(
                engine.dict.value("docs_table_of_contents").isNotEmpty
                    ? engine.dict.value("docs_table_of_contents")
                    : 'Table of Contents',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            for (int index = 0; index < currentPage.sections.length; index++) ...[
              Builder(
                builder: (context) {
                  final section = currentPage.sections[index];
                  final isSelected = _activeChipIndex == index;
                  final keyId = '${currentPage.id}_${section.id}';
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Material(
                      color: isSelected
                          ? colorScheme.primaryContainer.withValues(alpha: 0.7)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _scrollToSection(index, keyId),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                _getSectionIcon(section.id),
                                size: 15,
                                color: isSelected
                                    ? colorScheme.onPrimaryContainer
                                    : colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _cleanSectionTitle(section.title),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight: isSelected
                                        ? FontWeight.w600
                                        : FontWeight.normal,
                                    color: isSelected
                                        ? colorScheme.onPrimaryContainer
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final engine = context.watch<AIEngine>();
    final docService = DocService.instance;

    final markdownStyle = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: theme.textTheme.bodyMedium?.copyWith(
        color: colorScheme.onSurface,
        height: 1.55,
      ),
      h1: theme.textTheme.headlineSmall?.copyWith(
        color: colorScheme.primary,
        fontWeight: FontWeight.bold,
      ),
      h2: theme.textTheme.titleLarge?.copyWith(
        color: colorScheme.primary,
        fontWeight: FontWeight.bold,
      ),
      h3: theme.textTheme.titleMedium?.copyWith(
        color: colorScheme.secondary,
        fontWeight: FontWeight.w600,
      ),
      code: TextStyle(
        color: colorScheme.onSurfaceVariant,
        backgroundColor: colorScheme.surfaceContainerHighest,
        fontFamily: 'monospace',
        fontSize: 13,
      ),
      codeblockDecoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      codeblockPadding: const EdgeInsets.all(12),
      tableHead: TextStyle(
        fontWeight: FontWeight.bold,
        color: colorScheme.onSurface,
      ),
      tableBody: TextStyle(
        color: colorScheme.onSurface,
      ),
      tableBorder: TableBorder.all(
        color: colorScheme.outlineVariant,
        width: 1,
        borderRadius: BorderRadius.circular(8),
      ),
      tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      tableColumnWidth: const IntrinsicColumnWidth(),
      blockquoteDecoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        border: Border(
          left: BorderSide(color: colorScheme.primary, width: 4),
        ),
        borderRadius: BorderRadius.circular(4),
      ),
      a: TextStyle(
        color: colorScheme.primary,
        decoration: TextDecoration.underline,
      ),
    );

    final currentPage = docService.currentPage;
    final searchResults = _searchQuery.isNotEmpty
        ? docService.searchAll(_searchQuery)
        : <DocSearchResult>[];

    return Scaffold(
      backgroundColor:
          widget.embedded ? colorScheme.surfaceContainerLowest : null,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final bool showSidebar = constraints.maxWidth >= 840.0;
          final double clampedSidebarWidth =
              math.min(268.0, math.max(0.0, constraints.maxWidth * 0.34));
          final double targetSidebarWidth =
              showSidebar ? clampedSidebarWidth : 0.0;

          final Color headerBg = widget.embedded
              ? colorScheme.surfaceContainerLowest
              : colorScheme.surface;

          final Widget mainScroll = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ColoredBox(
                color: headerBg,
                child: AppBar(
                  primary: !widget.embedded,
                  elevation: 0,
                  scrolledUnderElevation: 0,
                  surfaceTintColor: Colors.transparent,
                  backgroundColor: headerBg,
                  automaticallyImplyLeading: false,
                  leading: widget.embedded
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.arrow_back_rounded),
                          onPressed:
                              widget.onBack ?? () => Navigator.pop(context),
                        ),
                  title: _isSearchOpen
                      ? TextField(
                          controller: _searchCtrl,
                          focusNode: _searchFocusNode,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: colorScheme.onSurface,
                          ),
                          decoration: InputDecoration(
                            hintText: engine.dict.value("search_docs").isNotEmpty
                                ? engine.dict.value("search_docs")
                                : 'Search all documentation topics...',
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(vertical: 8),
                            prefixIcon:
                                const Icon(Icons.search_rounded, size: 20),
                            prefixIconConstraints: const BoxConstraints(
                              minWidth: 36,
                              minHeight: 36,
                            ),
                          ),
                        )
                      : Text(
                          engine.dict.value("doc_explorer_title").isNotEmpty
                              ? engine.dict.value("doc_explorer_title")
                              : 'Documentation Explorer',
                        ),
                  actions: [
                    if (_isSearchOpen)
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        tooltip: engine.dict
                                .value("docs_clear_search")
                                .isNotEmpty
                            ? engine.dict.value("docs_clear_search")
                            : 'Close search',
                        onPressed: _closeSearch,
                      )
                    else ...[
                      IconButton(
                        icon: const Icon(Icons.search_rounded),
                        tooltip: engine.dict.value("search_docs").isNotEmpty
                            ? engine.dict.value("search_docs")
                            : 'Search documentation',
                        onPressed: _openSearch,
                      ),
                      if (docService.isSyncing)
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        )
                      else
                        IconButton(
                          icon: const Icon(Icons.sync_rounded),
                          tooltip: engine.dict.value("docs_sync_now").isNotEmpty
                              ? engine.dict.value("docs_sync_now")
                              : 'Sync Documentation',
                          onPressed: () async {
                            HapticFeedback.lightImpact();
                            await docService.syncRemoteDocs(force: true);
                          },
                        ),
                      IconButton(
                        icon: const Icon(Icons.open_in_new_rounded),
                        tooltip: currentPage != null
                            ? engine.dict
                                .value("docs_open_in_browser")
                                .replaceAll("%s", currentPage.title)
                            : engine.dict.value("docs_official_google_docs"),
                        onPressed: () async {
                          HapticFeedback.lightImpact();
                          final targetUrl = currentPage?.officialUrl ??
                              'https://developers.google.com/ml-kit/genai';
                          await launchUrl(
                            Uri.parse(targetUrl),
                            mode: LaunchMode.externalApplication,
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
              Divider(
                height: 1,
                thickness: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
              Expanded(
                child: ClipRect(
                  child: SingleChildScrollView(
                    controller: _scrollCtrl,
                    child: M3xAdaptiveContentFrame(
                  maxWidth: 820,
                  compactPadding: EdgeInsets.zero,
                  mediumPadding: const EdgeInsets.symmetric(horizontal: 8),
                  expandedPadding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Android-only AICore Quick Action Buttons (ML Kit GenAI section)
                      if (_isAndroid &&
                          _selectedCategory == DocService.categoryMlKit)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: () async {
                                    HapticFeedback.lightImpact();
                                    await engine.gemini.openAICoreDevSettings();
                                  },
                                  icon: const Icon(
                                    Icons.developer_mode_rounded,
                                    size: 18,
                                  ),
                                  label: Text(
                                    engine.dict
                                            .value("aicore_sys_settings")
                                            .isNotEmpty
                                        ? engine.dict
                                            .value("aicore_sys_settings")
                                        : 'AICore Settings',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                      horizontal: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  onPressed: () async {
                                    HapticFeedback.lightImpact();
                                    await engine.gemini.openAICorePlayStore();
                                  },
                                  icon: const Icon(
                                    Icons.storefront_rounded,
                                    size: 18,
                                  ),
                                  label: Text(
                                    engine.dict
                                            .value("check_play_store")
                                            .isNotEmpty
                                        ? engine.dict.value("check_play_store")
                                        : 'Check Play Store',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                      horizontal: 8,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                      // Compact Horizontal Category & TOC Chips (only when < 840dp)
                      if (!showSidebar && docService.allPages.isNotEmpty) ...[
                        if (docService.categories.length > 1)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                            child: SizedBox(
                              width: double.infinity,
                              child: _buildCategorySwitcher(
                                context,
                                engine,
                                docService,
                                compact: true,
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                engine.dict.value("docs_guides_categories"),
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (currentPage != null)
                                Flexible(
                                  child: _buildSyncStatusPill(
                                    context,
                                    engine,
                                    docService,
                                    currentPage,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Builder(
                          builder: (context) {
                            final compactPages =
                                docService.pagesForCategory(_selectedCategory);
                            return SizedBox(
                              height: 48,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16),
                                itemCount: compactPages.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(width: 8),
                                itemBuilder: (context, index) {
                                  final page = compactPages[index];
                                  final isSelected =
                                      page.id == docService.selectedPageId;
                                  return FilterChip(
                                    selected: isSelected,
                                    showCheckmark: false,
                                    avatar: Icon(
                                      _getPageIcon(page.icon),
                                      size: 16,
                                      color: isSelected
                                          ? colorScheme.onPrimaryContainer
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                    label: Text(page.title),
                                    onSelected: (_) =>
                                        _selectDocPage(docService, page),
                                  );
                                },
                              ),
                            );
                          },
                        ),
                      ],
                      if (!showSidebar &&
                          _searchQuery.isEmpty &&
                          currentPage != null &&
                          currentPage.sections.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                          child: Text(
                            engine.dict
                                    .value("docs_table_of_contents")
                                    .isNotEmpty
                                ? engine.dict.value("docs_table_of_contents")
                                : 'Table of Contents',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        SizedBox(
                          height: 42,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: currentPage.sections.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 8),
                            itemBuilder: (context, index) {
                              final section = currentPage.sections[index];
                              final isSelected = _activeChipIndex == index;
                              final keyId = '${currentPage.id}_${section.id}';
                              return FilterChip(
                                selected: isSelected,
                                showCheckmark: false,
                                avatar: Icon(
                                  _getSectionIcon(section.id),
                                  size: 15,
                                  color: isSelected
                                      ? colorScheme.onPrimaryContainer
                                      : colorScheme.onSurfaceVariant,
                                ),
                                label: Text(_cleanSectionTitle(section.title)),
                                onSelected: (_) =>
                                    _scrollToSection(index, keyId),
                              );
                            },
                          ),
                        ),
                      ],

                      // Content Area
                      if (_isLoading) ...[
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 48),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      ] else if (_searchQuery.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                          child: Text(
                            engine.dict
                                .value("docs_search_results_for")
                                .replaceAll("%s", _searchQuery)
                                .replaceAll(
                                  "%d",
                                  searchResults.length.toString(),
                                ),
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (searchResults.isEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.all(32.0),
                            child: Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.search_off_rounded,
                                    size: 56,
                                    color: colorScheme.outline,
                                  ),
                                  const SizedBox(height: 16),
                                  Text(
                                    engine.dict
                                        .value("docs_no_results_for")
                                        .replaceAll("%s", _searchQuery),
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.bodyLarge?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                  FilledButton.tonal(
                                    onPressed: () {
                                      HapticFeedback.lightImpact();
                                      _searchCtrl.clear();
                                    },
                                    child: Text(
                                      engine.dict.value("docs_clear_search"),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ] else ...[
                          ...searchResults.map((res) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              child: Card(
                                elevation: 0,
                                margin: EdgeInsets.zero,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                  side: BorderSide(
                                    color: colorScheme.outlineVariant,
                                  ),
                                ),
                                color: colorScheme.surfaceContainerLow,
                                child: Padding(
                                  padding: const EdgeInsets.all(16.0),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(
                                            _getSectionIcon(res.sectionTitle),
                                            color: colorScheme.primary,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              _cleanSectionTitle(
                                                res.sectionTitle,
                                              ),
                                              style: theme.textTheme.titleMedium
                                                  ?.copyWith(
                                                fontWeight: FontWeight.bold,
                                                color: colorScheme.primary,
                                              ),
                                            ),
                                          ),
                                          if (res.pageTitle.isNotEmpty)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: colorScheme
                                                    .surfaceContainerHigh,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              child: Text(
                                                res.pageTitle,
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: colorScheme
                                                      .onSurfaceVariant,
                                                  fontSize: 11,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const Divider(height: 20),
                                      MarkdownBody(
                                        data: res.content,
                                        selectable: true,
                                        styleSheet: markdownStyle,
                                        onTapLink: (text, href, title) async {
                                          await _handleLinkTap(href);
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }),
                          const SizedBox(height: 32),
                        ],
                      ] else if (currentPage != null) ...[
                        const SizedBox(height: 8),
                        ...currentPage.sections.map((section) {
                          final keyId = '${currentPage.id}_${section.id}';
                          final key = _sectionKeys[keyId];
                          return KeyedSubtree(
                            key: key,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              child: Card(
                                elevation: 0,
                                margin: EdgeInsets.zero,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                  side: BorderSide(
                                    color: colorScheme.outlineVariant,
                                  ),
                                ),
                                color: colorScheme.surfaceContainerLow,
                                child: Padding(
                                  padding: const EdgeInsets.all(16.0),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(
                                            _getSectionIcon(section.id),
                                            color: colorScheme.primary,
                                            size: 22,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Text(
                                              _cleanSectionTitle(section.title),
                                              style: theme.textTheme.titleMedium
                                                  ?.copyWith(
                                                fontWeight: FontWeight.bold,
                                                color: colorScheme.primary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const Divider(height: 24),
                                      MarkdownBody(
                                        data: section.content,
                                        selectable: true,
                                        styleSheet: markdownStyle,
                                        onTapLink: (text, href, title) async {
                                          await _handleLinkTap(href);
                                        },
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: Center(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                HapticFeedback.lightImpact();
                                final targetUrl = currentPage.officialUrl ??
                                    'https://developers.google.com/ml-kit/genai';
                                await launchUrl(
                                  Uri.parse(targetUrl),
                                  mode: LaunchMode.externalApplication,
                                );
                              },
                              icon:
                                  const Icon(Icons.open_in_new_rounded, size: 16),
                              label: Text(
                                engine.dict
                                    .value("docs_open_in_browser")
                                    .replaceAll("%s", currentPage.title),
                                overflow: TextOverflow.ellipsis,
                              ),
                              style: OutlinedButton.styleFrom(
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 36),
                      ],
                    ],
                  ),
                ),
              ),
                ),
              ),
            ],
          );

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                width: targetSidebarWidth,
                clipBehavior: Clip.hardEdge,
                decoration: const BoxDecoration(),
                child: clampedSidebarWidth > 0
                    ? OverflowBox(
                        alignment: AlignmentDirectional.centerStart,
                        minWidth: clampedSidebarWidth,
                        maxWidth: clampedSidebarWidth,
                        child: SizedBox(
                          width: clampedSidebarWidth,
                          child: IgnorePointer(
                            ignoring: !showSidebar,
                            child: ExcludeSemantics(
                              excluding: !showSidebar,
                              child: ExcludeFocus(
                                excluding: !showSidebar,
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      child: _buildWideTocSidebar(
                                        context,
                                        engine,
                                        docService,
                                        currentPage,
                                      ),
                                    ),
                                    VerticalDivider(
                                      width: 1,
                                      thickness: 1,
                                      color: colorScheme.outlineVariant
                                          .withValues(alpha: 0.5),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              Expanded(child: mainScroll),
            ],
          );
        },
      ),
    );
  }
}
