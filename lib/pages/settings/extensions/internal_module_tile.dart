part of '../extensions.dart';

/// Tile builder and SearXNG picker trigger for built-in internal tool modules.
extension _ExtensionsInternalModuleTile on _ExtensionsSettingsPageState {
  IconData _resolveInternalIcon(String moduleId) {
    switch (moduleId) {
      case InternalToolsService.moduleDocs:
        return Icons.menu_book_rounded;
      case InternalToolsService.moduleDevice:
        return Icons.battery_charging_full_rounded;
      case InternalToolsService.moduleWikipedia:
        return Icons.public_rounded;
      case InternalToolsService.moduleSearch:
        return Icons.travel_explore_rounded;
      case InternalToolsService.moduleWeather:
        return Icons.wb_sunny_rounded;
      default:
        return Icons.extension_rounded;
    }
  }

  List<M3xTool> _toolsForInternalModule(
    AIEngine engine,
    InternalExtensionModule mod,
  ) {
    return mod.tools
        .map(
          (spec) =>
              engine.toolRegistry.get(spec.name) ??
              M3xTool(
                name: spec.name,
                app: spec.app,
                packageName: mod.id,
                description: spec.description,
                parameters: spec.parameters,
              ),
        )
        .toList(growable: false);
  }

  /// Renders an internal tool module row with online badge, tool summary, and enable toggle.
  Widget _buildInternalModuleTile(
    BuildContext context,
    AIEngine engine,
    ColorScheme scheme,
    InternalExtensionModule mod,
  ) {
    final isEnabled = engine.isExtensionEnabled(mod.id);
    final modTools = _toolsForInternalModule(engine, mod);
    final toolNamesSummary = mod.toolNames.join(', ');
    final iconData = _resolveInternalIcon(mod.id);
    final isSearchModule = mod.id == InternalToolsService.moduleSearch;
    final parsedSearchHost = Uri.tryParse(engine.searxngInstanceUrl)?.host;
    final activeSearxngLabel = engine.searxngInstanceUrl.isEmpty
        ? engine.dict.value('searxng_instance_auto_badge')
        : (parsedSearchHost != null && parsedSearchHost.isNotEmpty
            ? parsedSearchHost
            : engine.searxngInstanceUrl);

    return MergeSemantics(
      child: InkWell(
        onTap: isSearchModule
            ? () => _openSearxngPicker(context, engine)
            : () => _showExtensionDetails(
                  context,
                  mod.id,
                  modTools,
                  isEnabled,
                  customTitle: mod.localizedTitle(engine.dict),
                  customIcon: iconData,
                ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: isEnabled
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  iconData,
                  color: isEnabled
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            mod.localizedTitle(engine.dict),
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (mod.requiresInternet) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.tertiaryContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              engine.dict.value("online_badge"),
                              style: TextStyle(
                                color: scheme.onTertiaryContainer,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      mod.localizedDescription(engine.dict),
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      "${mod.tools.length} ${mod.tools.length == 1 ? engine.dict.value("tool_singular") : engine.dict.value("tool_plural")} · $toolNamesSummary${isSearchModule ? " · $activeSearxngLabel" : ""}",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.outline,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch(
                value: isSearchModule
                    ? (isEnabled && engine.searxngInstanceUrl.trim().isNotEmpty)
                    : isEnabled,
                onChanged: (val) async {
                  if (isSearchModule &&
                      val &&
                      engine.searxngInstanceUrl.trim().isEmpty) {
                    _openSearxngPicker(context, engine);
                    return;
                  }
                  await engine.setExtensionEnabled(mod.id, val);
                  _setStateIfMounted(() {});
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSearxngPicker(BuildContext context, AIEngine engine) {
    final scheme = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (bottomSheetContext) => const _SearxngInstancePickerSheet(),
    );
  }
}
