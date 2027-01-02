part of 'elements.dart';

/// Extracts and parses an M3x agentic tool call from [text], if present.
Map<String, dynamic>? _extractToolCall(String text) {
  return M3xToolCallParser.extract(text);
}

/// Returns true immediately as soon as [text] begins streaming a JSON/fenced tool draft.
bool looksLikeStreamingToolDraft(String text) {
  final trimmed = text.trimLeft();
  if (trimmed.isEmpty) return false;
  final lower = trimmed.toLowerCase();
  if (trimmed.startsWith('{') ||
      lower.startsWith('```json') ||
      RegExp(r'^```(?:json)?\s*\{', caseSensitive: false).hasMatch(trimmed)) {
    return true;
  }
  return M3xToolCallParser.looksLikeIncompleteToolCall(text);
}

bool _looksLikeStreamingToolDraft(String text) =>
    looksLikeStreamingToolDraft(text);

/// Uses full [M3xToolCallParser.extract] if complete, or regex-extracts partial fields mid-stream.
Map<String, dynamic> _extractPartialToolCall(String text) {
  final full = M3xToolCallParser.extract(text);
  if (full != null) return full;

  final partial = <String, dynamic>{};
  final toolMatch = RegExp(
    r'''["'](?:tool|name|method)["']\s*:\s*["']((?:\\.|[^"'\\\r\n])*)["']''',
  ).firstMatch(text);
  if (toolMatch != null) {
    final val = toolMatch.group(1)?.replaceAll(r'\_', '_').replaceAll(r'\"', '"').trim() ?? '';
    if (val.isNotEmpty) partial['tool'] = val;
  }

  final descMatch = RegExp(
    r'''["']description["']\s*:\s*["']((?:\\.|[^"'\\\r\n])*)["']''',
  ).firstMatch(text);
  if (descMatch != null) {
    final val = descMatch.group(1)?.replaceAll(r'\_', '_').replaceAll(r'\"', '"').trim() ?? '';
    if (val.isNotEmpty) partial['description'] = val;
  }

  final appMatch = RegExp(
    r'''["']app["']\s*:\s*["']((?:\\.|[^"'\\\r\n])*)["']''',
  ).firstMatch(text);
  if (appMatch != null) {
    final val = appMatch.group(1)?.replaceAll(r'\_', '_').replaceAll(r'\"', '"').trim() ?? '';
    if (val.isNotEmpty) partial['app'] = val;
  }

  return partial;
}

bool _isVerboseToolDescription(String? desc) {
  final trimmed = desc?.trim() ?? '';
  if (trimmed.isEmpty || trimmed.length > 44) return true;
  final lower = trimmed.toLowerCase();
  return lower.startsWith('returns ') ||
      lower.startsWith('checks whether ') ||
      lower.startsWith('provides ') ||
      lower.startsWith('retrieves ') ||
      lower.startsWith('lists ') ||
      lower.startsWith('searches official ');
}

/// Converts raw snake_case/camelCase tool identifiers into concise human-readable status titles.
String _humanizeToolName(String toolName, {String appName = '', Dictionary? dict}) {
  final trimmed = toolName.trim();
  if (trimmed.isEmpty) {
    return text._dictOrDefault(dict, 'tool_selecting', 'Selecting a tool...');
  }
  final lower = trimmed.toLowerCase();
  if (lower == 'query_aicore_documentation') {
    return text._dictOrDefault(dict, 'tool_searching_docs', 'Searching documentation');
  }
  if (lower == 'inspect_screen') {
    return text._dictOrDefault(dict, 'tool_inspecting_screen', 'Inspecting screen');
  }
  if (lower == 'get_battery_status') {
    return text._dictOrDefault(dict, 'tool_checking_battery', 'Checking battery');
  }
  if (lower == 'wikipedia_summary') {
    return text._dictOrDefault(dict, 'tool_searching_wikipedia', 'Searching Wikipedia');
  }
  if (lower == 'wikipedia_details') {
    return text._dictOrDefault(dict, 'tool_reading_wikipedia', 'Reading Wikipedia');
  }
  if (lower == 'web_search' || lower == 'duckduckgo_search') {
    return text._dictOrDefault(dict, 'tool_searching_web', 'Searching the web');
  }
  if (lower == 'weather_forecast') {
    return text._dictOrDefault(dict, 'tool_checking_weather', 'Checking weather');
  }

  final normalized = trimmed
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .toLowerCase();
  final rawTokens = normalized
      .split(RegExp(r'[_\-.:/\s]+'))
      .where((t) => t.isNotEmpty)
      .toList();

  final appSlug = appName.trim().toLowerCase().split('.').last;
  final prefixes = <String>{
    'alerts',
    'demo',
    'ptk',
    'paios',
    'geminilocal',
    'ggscanus',
    'binotool',
    'the2k48',
    'm3x',
    'mesh',
    'app',
    if (appSlug.isNotEmpty) appSlug,
  };
  while (rawTokens.length > 1 && prefixes.contains(rawTokens.first)) {
    rawTokens.removeAt(0);
  }
  if (rawTokens.isEmpty) {
    return text._dictOrDefault(dict, 'tool_selecting', 'Selecting a tool...');
  }

  const verbMap = <String, String>{
    'get': 'Checking',
    'check': 'Checking',
    'fetch': 'Fetching',
    'read': 'Reading',
    'list': 'Listing',
    'search': 'Searching',
    'query': 'Searching',
    'find': 'Finding',
    'run': 'Running',
    'exec': 'Running',
    'execute': 'Running',
    'create': 'Creating',
    'add': 'Adding',
    'update': 'Updating',
    'set': 'Setting',
    'delete': 'Deleting',
    'remove': 'Removing',
    'sync': 'Syncing',
    'refresh': 'Refreshing',
    'open': 'Opening',
    'launch': 'Opening',
    'toggle': 'Toggling',
    'analyze': 'Analyzing',
    'inspect': 'Inspecting',
    'ping': 'Pinging',
    'send': 'Sending',
  };
  const listAdjectives = <String>{
    'active',
    'all',
    'open',
    'recent',
    'pending',
    'enabled',
    'installed',
    'available',
  };

  final first = rawTokens.first;
  final mappedVerb = verbMap[first];
  if (mappedVerb != null) {
    final rest = rawTokens.skip(1).take(3).toList();
    if (rest.isEmpty) {
      return first == 'ping' ? 'Pinging service' : '$mappedVerb status';
    }
    if (first == 'list' && rest.length == 1 && listAdjectives.contains(rest[0])) {
      return '$mappedVerb ${rest[0]} items';
    }
    return '$mappedVerb ${rest.join(' ')}';
  }

  final words = rawTokens.take(4).toList();
  final firstWord = words.first;
  final capitalized = '${firstWord[0].toUpperCase()}${firstWord.substring(1)}';
  return words.length > 1 ? '$capitalized ${words.skip(1).join(' ')}' : capitalized;
}

/// Normalized representation of a raw tool result string, distinguishing JSON-RPC/MCP/engine errors.
class _ParsedToolResult {
  final bool hasResult;
  final bool isError;
  final int? errorCode;
  final String? errorMessage;
  final String displayText;

  const _ParsedToolResult({
    required this.hasResult,
    required this.isError,
    this.errorCode,
    this.errorMessage,
    required this.displayText,
  });

  factory _ParsedToolResult.fromRaw(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) {
      return const _ParsedToolResult(
        hasResult: false,
        isError: false,
        displayText: '',
      );
    }

    const encoder = JsonEncoder.withIndent('  ');

    // System-recorded [TOOL ERROR ...] entry from AIEngine
    if (trimmed.startsWith('[TOOL ERROR')) {
      final errMatch = RegExp(
        r'^\[TOOL ERROR[^\]]*\]\s*([\s\S]*?)(?:\s+You MUST inform the user[\s\S]*)?$',
      ).firstMatch(trimmed);
      final cleaned = (errMatch?.group(1) ?? trimmed).trim();
      return _ParsedToolResult(
        hasResult: true,
        isError: true,
        errorMessage: cleaned,
        displayText: cleaned,
      );
    }

    try {
      final decoded = jsonDecode(trimmed);
      final pretty = encoder.convert(decoded);
      if (decoded is Map) {
        final errorField = decoded['error'];
        if (errorField is Map) {
          final codeVal = errorField['code'];
          final int? codeInt = codeVal is int
              ? codeVal
              : int.tryParse(codeVal?.toString() ?? '');
          final msg = errorField['message']?.toString();
          return _ParsedToolResult(
            hasResult: true,
            isError: true,
            errorCode: codeInt,
            errorMessage: msg,
            displayText: pretty,
          );
        }
        if (errorField != null &&
            errorField != false &&
            errorField.toString().trim().isNotEmpty) {
          return _ParsedToolResult(
            hasResult: true,
            isError: true,
            errorMessage: errorField.toString(),
            displayText: pretty,
          );
        }

        // Direct JSON-RPC / M3xToolError payload: {"code": -32603, "message": ...}
        final codeVal = decoded['code'];
        final int? codeInt = codeVal is int
            ? codeVal
            : int.tryParse(codeVal?.toString() ?? '');
        final bool isJsonRpcErr = codeInt != null &&
            codeInt < 0 &&
            decoded.containsKey('message');
        final bool isMcpErr = decoded['isError'] == true;
        if (isJsonRpcErr || isMcpErr) {
          return _ParsedToolResult(
            hasResult: true,
            isError: true,
            errorCode: codeInt,
            errorMessage: decoded['message']?.toString() ??
                decoded['detail']?.toString(),
            displayText: pretty,
          );
        }
      }
      return _ParsedToolResult(
        hasResult: true,
        isError: false,
        displayText: pretty,
      );
    } catch (_) {
      return _ParsedToolResult(
        hasResult: true,
        isError: false,
        displayText: trimmed,
      );
    }
  }
}

/// A dedicated Material 3 expandable card widget for agentic tool calls in chat.
class ToolCallBubble extends StatefulWidget {
  final Map<String, dynamic> toolCall;
  final String rawMessage;
  final String? toolResult;
  final Dictionary? dict;
  final bool embeddedInBubble;
  final bool? isInProgress;

  const ToolCallBubble({
    super.key,
    required this.toolCall,
    required this.rawMessage,
    this.toolResult,
    this.dict,
    this.embeddedInBubble = false,
    this.isInProgress,
  });

  @override
  State<ToolCallBubble> createState() => _ToolCallBubbleState();
}

class _ToolCallBubbleState extends State<ToolCallBubble> {
  bool _isExpanded = false;

  String _formatJson(dynamic data) {
    const encoder = JsonEncoder.withIndent('  ');
    try {
      if (data is String) {
        final decoded = jsonDecode(data);
        return encoder.convert(decoded);
      }
      return encoder.convert(data);
    } catch (_) {
      return data?.toString() ?? '';
    }
  }

  Map<String, dynamic> _extractArguments(dynamic rawArgs) {
    if (rawArgs is Map) {
      return Map<String, dynamic>.from(rawArgs);
    }
    if (rawArgs is String && rawArgs.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawArgs);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    return <String, dynamic>{};
  }

  Widget _buildCodePanel({
    required Color backgroundColor,
    required Color borderColor,
    required Color textColor,
    required String content,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: SingleChildScrollView(
          child: SelectableText(
            content,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              color: textColor,
            ),
          ),
        ),
      ),
    );
  }

  String? _resolveLiveSubAgentStatus(PaiosChatController? controller) {
    if (controller == null) return null;
    if (!controller.isLoading && !controller.isGenerating) return null;
    final String trimmed = controller.status.trim();
    if (trimmed.startsWith('Routing ') ||
        trimmed.startsWith('Calling ') ||
        trimmed.startsWith('Distilling ')) {
      return trimmed;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dict = widget.dict;

    final rawToolName = (widget.toolCall['tool'] ??
            widget.toolCall['name'] ??
            widget.toolCall['method'] ??
            '')
        .toString()
        .trim();
    final toolName = rawToolName.isEmpty ? 'tool' : rawToolName;
    final appName = (widget.toolCall['app'] ?? '').toString().trim();
    final arguments = _extractArguments(
      widget.toolCall['arguments'] ??
          widget.toolCall['params'] ??
          widget.toolCall['args'],
    );
    final desc = widget.toolCall['description']?.toString().trim();
    final parsedResult = _ParsedToolResult.fromRaw(widget.toolResult);

    final bool canShowLiveStatus =
        !parsedResult.hasResult && (widget.isInProgress ?? true);
    final PaiosChatController? controller =
        canShowLiveStatus ? maybeReadChatController(context) : null;

    final IconData toolIcon = parsedResult.isError
        ? Icons.error_outline_rounded
        : (rawToolName == 'query_aicore_documentation'
            ? Icons.menu_book_rounded
            : (rawToolName == 'inspect_screen'
                ? Icons.screenshot_monitor_rounded
                : (rawToolName.contains('battery')
                    ? Icons.battery_charging_full_rounded
                    : Icons.build_circle_outlined)));

    final String title;
    if (!_isVerboseToolDescription(desc)) {
      title = desc!;
    } else if (rawToolName.isEmpty) {
      title = text._dictOrDefault(dict, 'tool_selecting', 'Selecting a tool...');
    } else {
      title = _humanizeToolName(rawToolName, appName: appName, dict: dict);
    }

    final Color badgeBg = parsedResult.isError
        ? colorScheme.errorContainer
        : colorScheme.primaryContainer.withValues(alpha: 0.8);
    final Color badgeFg = parsedResult.isError
        ? colorScheme.onErrorContainer
        : colorScheme.onPrimaryContainer;

    final String resultLabelBase = text._dictOrDefault(dict, 'tool_result', 'Tool Result');
    final String resultLabel = parsedResult.isError && parsedResult.errorCode != null
        ? '$resultLabelBase (${parsedResult.errorCode})'
        : resultLabelBase;

    Widget buildBubble(String? liveSubAgentStatus) {
      final Color cardBorderColor = parsedResult.isError
          ? colorScheme.error.withValues(alpha: 0.55)
          : (liveSubAgentStatus != null
              ? colorScheme.primary.withValues(alpha: 0.45)
              : colorScheme.outlineVariant.withValues(alpha: 0.5));

      final Widget headerRow = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: badgeBg,
              shape: BoxShape.circle,
            ),
            child: Icon(
              toolIcon,
              size: 16,
              color: badgeFg,
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            fit: FlexFit.loose,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (liveSubAgentStatus != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(
                      key: const ValueKey<String>('tool_call_live_status'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 10,
                          height: 10,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.75,
                            color: colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            liveSubAgentStatus,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  )
                else if (parsedResult.isError &&
                    parsedResult.errorMessage != null &&
                    parsedResult.errorMessage!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      parsedResult.errorCode != null
                          ? '[${parsedResult.errorCode}] ${parsedResult.errorMessage}'
                          : parsedResult.errorMessage!,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.error,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          AnimatedRotation(
            turns: _isExpanded ? 0.5 : 0.0,
            duration: const Duration(milliseconds: 200),
            child: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 20,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      );

      final Widget innerContent = Padding(
        padding: widget.embeddedInBubble
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            headerRow,
            if (_isExpanded) ...[
              SizedBox(height: widget.embeddedInBubble ? 10 : 12),
              Divider(
                height: 1,
                thickness: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
              const SizedBox(height: 10),

              // Tool Request
              Text(
                text._dictOrDefault(dict, 'tool_request', 'Tool Request'),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: colorScheme.primary,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 4),
              _buildCodePanel(
                backgroundColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
                borderColor: colorScheme.outlineVariant.withValues(alpha: 0.3),
                textColor: colorScheme.onSurface,
                content: _formatJson({
                  'tool': toolName,
                  if (widget.toolCall['app'] != null) 'app': widget.toolCall['app'],
                  if (desc != null && desc.isNotEmpty) 'description': desc,
                  'arguments': arguments,
                }),
              ),

              // Tool Result (if present)
              if (parsedResult.hasResult) ...[
                const SizedBox(height: 10),
                Text(
                  resultLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: parsedResult.isError
                        ? colorScheme.error
                        : colorScheme.secondary,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 4),
                _buildCodePanel(
                  backgroundColor: parsedResult.isError
                      ? colorScheme.errorContainer.withValues(alpha: 0.45)
                      : colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
                  borderColor: parsedResult.isError
                      ? colorScheme.error.withValues(alpha: 0.4)
                      : colorScheme.outlineVariant.withValues(alpha: 0.3),
                  textColor: parsedResult.isError
                      ? colorScheme.onErrorContainer
                      : colorScheme.onSurface,
                  content: parsedResult.displayText,
                ),
              ],
            ],
          ],
        ),
      );

      if (widget.embeddedInBubble) {
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              HapticFeedback.lightImpact();
              setState(() {
                _isExpanded = !_isExpanded;
              });
            },
            child: innerContent,
          ),
        );
      }

      return LayoutBuilder(
        builder: (context, constraints) {
          final double availableWidth =
              constraints.hasBoundedWidth && constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : (MediaQuery.maybeSizeOf(context)?.width ?? 400.0);
          final double maxBubbleWidth = availableWidth < 200.0
              ? availableWidth
              : (availableWidth * 0.85).clamp(180.0, 560.0).clamp(0.0, availableWidth);

          return Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubbleWidth),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: cardBorderColor,
                    width: 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      setState(() {
                        _isExpanded = !_isExpanded;
                      });
                    },
                    child: innerContent,
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    if (canShowLiveStatus && controller != null) {
      return ListenableBuilder(
        listenable: controller,
        builder: (context, _) =>
            buildBubble(_resolveLiveSubAgentStatus(controller)),
      );
    }

    return buildBubble(null);
  }
}
