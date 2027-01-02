part of 'extensions.dart';

/// Bottom sheet for configuring, testing, and saving a custom SearXNG instance URL for web search.
class _SearxngInstancePickerSheet extends StatefulWidget {
  const _SearxngInstancePickerSheet();

  @override
  State<_SearxngInstancePickerSheet> createState() =>
      _SearxngInstancePickerSheetState();
}

class _SearxngInstancePickerSheetState
    extends State<_SearxngInstancePickerSheet> {
  final TextEditingController _customUrlController = TextEditingController();
  bool _initializedUrl = false;
  bool _isSavingCustom = false;
  bool _isTestingCustom = false;
  ({bool ok, int latencyMs, int resultCount, String? error})? _customTestResult;

  @override
  void dispose() {
    _customUrlController.dispose();
    super.dispose();
  }

  Future<void> _selectAuto(AIEngine engine) async {
    HapticFeedback.selectionClick();
    await engine.setSearxngInstanceUrl('');
    await engine.setExtensionEnabled(
      InternalToolsService.moduleSearch,
      false,
    );
    if (!mounted) return;
    setState(() {
      _customUrlController.clear();
      _customTestResult = null;
    });
  }

  /// Probes the entered SearXNG URL and records latency, result count, or connection error.
  Future<void> _testCustomUrl(AIEngine engine) async {
    final url = _customUrlController.text.trim();
    if (url.isEmpty) return;
    HapticFeedback.lightImpact();
    setState(() {
      _isTestingCustom = true;
      _customTestResult = null;
    });
    try {
      final res = await engine.internalToolsService.testSearxngInstance(url);
      if (!mounted) return;
      setState(() {
        _customTestResult = res;
        _isTestingCustom = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _customTestResult = (
          ok: false,
          latencyMs: 0,
          resultCount: 0,
          error: e.toString(),
        );
        _isTestingCustom = false;
      });
    }
  }

  /// Persists the custom SearXNG URL and enables the built-in search tool module.
  Future<void> _saveCustomUrl(AIEngine engine) async {
    final url = _customUrlController.text.trim();
    if (url.isEmpty) return;
    setState(() => _isSavingCustom = true);
    try {
      await engine.setSearxngInstanceUrl(url);
      await engine.setExtensionEnabled(
        InternalToolsService.moduleSearch,
        true,
      );
      if (!mounted) return;
      HapticFeedback.lightImpact();
      setState(() => _isSavingCustom = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(engine.dict.value('saved')),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _isSavingCustom = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final successBg = isDark
        ? Colors.green.shade900.withValues(alpha: 0.45)
        : Colors.green.shade50;
    final successFg = isDark ? Colors.green.shade200 : Colors.green.shade800;

    return Consumer<AIEngine>(
      builder: (context, engine, _) {
        if (!_initializedUrl) {
          _customUrlController.text = engine.searxngInstanceUrl;
          _initializedUrl = true;
        }

        final currentUrl = engine.searxngInstanceUrl.trim();
        final keyboardInset = MediaQuery.of(context).viewInsets.bottom;

        return Padding(
          padding: EdgeInsets.only(bottom: keyboardInset),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 16, 12),
                    child: Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Icon(
                            Icons.travel_explore_rounded,
                            color: scheme.onPrimaryContainer,
                            size: 26,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            engine.dict.value('searxng_picker_title'),
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          engine.dict.value('searxng_custom_url_label'),
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _customUrlController,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            hintText:
                                engine.dict.value('searxng_custom_url_hint'),
                            filled: true,
                            fillColor: scheme.surfaceContainer,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: BorderSide(
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: BorderSide(
                                color: scheme.primary,
                                width: 2,
                              ),
                            ),
                            suffixIcon: _customUrlController.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear_rounded),
                                    onPressed: () {
                                      _customUrlController.clear();
                                      setState(() => _customTestResult = null);
                                    },
                                  )
                                : null,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _isTestingCustom ||
                                      _customUrlController.text.trim().isEmpty
                                  ? null
                                  : () => _testCustomUrl(engine),
                              icon: _isTestingCustom
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.network_check_rounded,
                                      size: 18,
                                    ),
                              label: Text(
                                _isTestingCustom
                                    ? engine.dict.value('searxng_testing')
                                    : engine.dict
                                        .value('searxng_test_connection'),
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: _isSavingCustom ||
                                      _customUrlController.text.trim().isEmpty
                                  ? null
                                  : () => _saveCustomUrl(engine),
                              icon: _isSavingCustom
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.check_rounded, size: 18),
                              label: Text(
                                engine.dict.value('searxng_save_custom'),
                              ),
                            ),
                            if (currentUrl.isNotEmpty)
                              TextButton.icon(
                                onPressed: _isSavingCustom || _isTestingCustom
                                    ? null
                                    : () => _selectAuto(engine),
                                icon: const Icon(
                                  Icons.restart_alt_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  engine.dict.tryValue(
                                        'searxng_reset_default',
                                      ) ??
                                      'Use Wikipedia',
                                ),
                              ),
                          ],
                        ),
                        if (_customTestResult != null) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: _customTestResult!.ok
                                  ? successBg
                                  : scheme.errorContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  _customTestResult!.ok
                                      ? Icons.check_circle_outline_rounded
                                      : Icons.error_outline_rounded,
                                  size: 18,
                                  color: _customTestResult!.ok
                                      ? successFg
                                      : scheme.onErrorContainer,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _customTestResult!.ok
                                        ? "${engine.dict.value('searxng_test_success')} · ${_customTestResult!.latencyMs}ms · ${_customTestResult!.resultCount}"
                                        : "${engine.dict.value('searxng_test_failed')}${(_customTestResult!.error?.isNotEmpty ?? false) ? ': ${_customTestResult!.error}' : ''}",
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: _customTestResult!.ok
                                          ? successFg
                                          : scheme.onErrorContainer,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                engine.dict.value('searxng_auto_desc'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
