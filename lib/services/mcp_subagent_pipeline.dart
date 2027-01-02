import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'mcp_client_service.dart';

/// Executes an isolated, empty-context on-device model turn.
typedef IsolatedModelRunner = Future<String> Function({
  required String systemInstruction,
  required String prompt,
});

/// Outcome of a full [McpSubagentPipeline.execute] run.
class McpPipelineResult {
  final String toolName;
  final Map<String, dynamic> arguments;
  final String rawResponse;
  final String distilledResponse;
  final bool wasDistilled;
  final int chunksProcessed;
  final String? error;

  const McpPipelineResult({
    required this.toolName,
    required this.arguments,
    required this.rawResponse,
    required this.distilledResponse,
    required this.wasDistilled,
    required this.chunksProcessed,
    this.error,
  });
}

/// On-device Sub-Agent Tool Router and Map-Reduce Result Distiller for remote
/// MCP servers.
class McpSubagentPipeline {
  final McpClientService client;
  final void Function(String level, String message)? onLog;

  const McpSubagentPipeline(this.client, {this.onLog});

  void _log(
    String level,
    String message, {
    void Function(String level, String message)? onLog,
  }) {
    final logger = onLog ?? this.onLog;
    if (logger != null) {
      logger(level, message);
    } else {
      debugPrint('McpSubagentPipeline [$level]: $message');
    }
  }

  /// Generates a concise 1-sentence summary of what [server] can do.
  ///
  /// Uses [serverInstructions] directly when concise (`<= 180` chars),
  /// otherwise calls [runModel] if provided, falling back to a deterministic
  /// tool-name summary on empty output or error.
  Future<String> summarizeServerCapabilities(
    McpServerConfig server, {
    String? serverInstructions,
    IsolatedModelRunner? runModel,
  }) async {
    final trimmedInstructions = serverInstructions?.trim();
    if (trimmedInstructions != null &&
        trimmedInstructions.isNotEmpty &&
        trimmedInstructions.length <= 180) {
      return trimmedInstructions;
    }

    final toolList =
        server.enabledTools.isNotEmpty ? server.enabledTools : server.tools;
    final topNames = toolList.take(5).map((t) => t.name).toList();
    final fallback = toolList.isEmpty
        ? '${server.name} (0 tools)'
        : '${server.name} (${toolList.length} tools: ${topNames.join(', ')})';

    if (runModel == null || toolList.isEmpty) {
      return fallback;
    }

    final buffer = StringBuffer();
    for (final tool in toolList) {
      final entry = tool.title.trim().isNotEmpty
          ? '${tool.name} (${tool.title.trim()})'
          : tool.name;
      if (buffer.isNotEmpty) {
        if (buffer.length + entry.length + 2 > 600) break;
        buffer.write(', ');
      } else if (entry.length > 600) {
        buffer.write(entry.substring(0, 600));
        break;
      }
      buffer.write(entry);
    }

    try {
      final raw = await runModel(
        systemInstruction:
            'Write one concise sentence (<= 22 words) describing what this MCP server can do based on its tool list.',
        prompt: 'Server: ${server.name}\nTools: $buffer',
      );
      final cleaned = raw
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .replaceAll(RegExp(r'^["`]+|["`]+$'), '')
          .trim();
      if (cleaned.isNotEmpty) {
        return cleaned;
      }
    } catch (_) {
      // Fall back to deterministic summary below.
    }

    return fallback;
  }

  /// Executes the two-stage MCP sub-agent pipeline:
  ///
  /// 1. **Stage 1 (Tool Router)**: Shortlists up to 6 relevant enabled tools
  ///    and asks [runModel] in an isolated context to choose the exact tool and
  ///    arguments JSON.
  /// 2. **Stage 2 (Execute + Slim + Optional Map-Reduce Distiller)**: Calls the
  ///    MCP tool, compacts the payload via [McpClientService.slimMcpResponse],
  ///    and if it exceeds [distillThresholdChars], distills it across up to
  ///    [maxChunks] chunks of [chunkSizeChars].
  Future<McpPipelineResult> execute({
    required McpServerConfig server,
    required String userRequest,
    required IsolatedModelRunner runModel,
    String preferredLocale = 'en',
    int distillThresholdChars = 3400,
    int chunkSizeChars = 3200,
    int maxChunks = 2,
    void Function(String status)? onStatus,
    void Function(String level, String message)? onLog,
    bool Function()? isCancelled,
    Future<bool> Function(
      McpServerConfig server,
      McpToolDefinition tool,
      Map<String, dynamic> args,
    )? onConfirmToolCall,
  }) async {
    McpPipelineResult cancelledResult({
      String toolName = '',
      Map<String, dynamic> arguments = const <String, dynamic>{},
    }) =>
        McpPipelineResult(
          toolName: toolName,
          arguments: arguments,
          rawResponse: '',
          distilledResponse: '',
          wasDistilled: false,
          chunksProcessed: 0,
          error: 'Cancelled by user.',
        );

    if (isCancelled?.call() == true) {
      return cancelledResult();
    }

    final enabledTools = server.enabledTools;
    if (enabledTools.isEmpty) {
      return McpPipelineResult(
        toolName: '',
        arguments: const <String, dynamic>{},
        rawResponse: '',
        distilledResponse: '',
        wasDistilled: false,
        chunksProcessed: 0,
        error: 'No enabled tools available on ${server.name}.',
      );
    }

    // Stage 1: Tool Router
    onStatus?.call('Routing ${server.name} tool…');
    final shortlisted = McpClientService.shortlistTools(
      userRequest,
      enabledTools,
      maxTools: 6,
    );

    String selectedTool;
    Map<String, dynamic> selectedArgs = const <String, dynamic>{};

    final canSkipRouter =
        shortlisted.length == 1 && !_hasSchemaProperties(shortlisted.first);

    if (canSkipRouter) {
      selectedTool = shortlisted.first.name;
    } else {
      final toolSchemas = shortlisted
          .map((t) => '- ${t.toCompactSchemaLine()}')
          .join('\n');
      String routerRaw = '';
      ({String tool, Map<String, dynamic> arguments})? parsed;
      try {
        routerRaw = await runModel(
          systemInstruction:
              'You are a tool router. Assistant identity: PAIOS by Puzzak (GitHub repo: Puzzaks/PAIOS). Pick the single best tool for the user request and reply ONLY with strict JSON: {"tool":"<exact_name>","arguments":{...}}. Omit optional (?) arguments unless the user explicitly gave a value—never pass "default", "none", or "unknown". No markdown or commentary.',
          prompt: 'Tools:\n$toolSchemas\n\nUser request: $userRequest',
        );
        parsed = _parseRouterJson(
          routerRaw,
          shortlisted: shortlisted,
          allEnabled: enabledTools,
        );
      } catch (e) {
        return McpPipelineResult(
          toolName: '',
          arguments: const <String, dynamic>{},
          rawResponse: '',
          distilledResponse: '',
          wasDistilled: false,
          chunksProcessed: 0,
          error: 'Tool routing failed for ${server.name}: $e',
        );
      }

      if (parsed == null) {
        final rescued = _rescueRouterSelection(
          routerRaw,
          userRequest: userRequest,
          shortlisted: shortlisted,
          allEnabled: enabledTools,
        );
        final rawSnippet = _sanitizeLogSnippet(routerRaw, maxChars: 160);
        if (rescued != null) {
          _log(
            'warning',
            'MCP router fallback (${rescued.strategy}) on ${server.name} -> '
            '${rescued.tool}; raw="$rawSnippet"',
            onLog: onLog,
          );
          parsed = (tool: rescued.tool, arguments: rescued.arguments);
        } else {
          _log(
            'warning',
            'MCP router failed on ${server.name}; raw="$rawSnippet"',
            onLog: onLog,
          );
          return McpPipelineResult(
            toolName: '',
            arguments: const <String, dynamic>{},
            rawResponse: '',
            distilledResponse: '',
            wasDistilled: false,
            chunksProcessed: 0,
            error:
                'Router could not select a valid tool on ${server.name} for this request.',
          );
        }
      }
      selectedTool = parsed.tool;
      selectedArgs = parsed.arguments;
    }

    if (isCancelled?.call() == true) {
      return cancelledResult(toolName: selectedTool, arguments: selectedArgs);
    }

    // Sanitize router args against the chosen tool's JSON Schema enum constraints.
    McpToolDefinition? selectedToolDef;
    for (final t in enabledTools) {
      if (t.name == selectedTool) {
        selectedToolDef = t;
        selectedArgs = t.sanitizeArguments(selectedArgs);
        break;
      }
    }

    // Confirmation gate for non-read-only or destructive tools.
    if (onConfirmToolCall != null && selectedToolDef != null) {
      final requiresConfirmation = selectedToolDef.destructiveHint == true ||
          selectedToolDef.readOnlyHint == false;
      if (requiresConfirmation) {
        final confirmed = await onConfirmToolCall(
          server,
          selectedToolDef,
          selectedArgs,
        );
        if (!confirmed) {
          return McpPipelineResult(
            toolName: selectedTool,
            arguments: selectedArgs,
            rawResponse: '',
            distilledResponse: '',
            wasDistilled: false,
            chunksProcessed: 0,
            error: 'Tool call "$selectedTool" was declined by the user.',
          );
        }
        if (isCancelled?.call() == true) {
          return cancelledResult(
            toolName: selectedTool,
            arguments: selectedArgs,
          );
        }
      }
    }

    // Stage 2: Execute + 1-Shot Self-Healing Argument Retry + Slim
    onStatus?.call('Calling $selectedTool…');
    var activeServer = server;
    String? activeSessionId;
    McpToolCallResult? callResult;
    Object? callError;

    try {
      try {
        callResult = await client.callToolDetailed(
          activeServer,
          toolName: selectedTool,
          arguments: selectedArgs,
          closeSessionOnComplete: false,
        );
        activeServer = callResult.updatedServer;
        activeSessionId = callResult.sessionId;
      } catch (e) {
        callError = e;
      }

      if (isCancelled?.call() == true) {
        return cancelledResult(toolName: selectedTool, arguments: selectedArgs);
      }

      // Only trigger argument-repair retry on an explicit transport/RPC error
      // or an MCP tool result flagged with `isError == true` (never regex-scan
      // successful tool output text).
      final bool hasToolError =
          callError != null || (callResult != null && callResult.isError);
      final String errorCandidate = callError != null
          ? callError.toString()
          : (callResult?.text ?? '');

      if (hasToolError &&
          selectedToolDef != null &&
          looksLikeCorrectableToolError(errorCandidate)) {
        if (isCancelled?.call() == true) {
          return cancelledResult(
            toolName: selectedTool,
            arguments: selectedArgs,
          );
        }
        onStatus?.call('Retrying $selectedTool…');
        try {
          final errorExcerpt = _clampText(errorCandidate, 400);
          final repairRaw = await runModel(
            systemInstruction:
                'You are a tool argument repair assistant. Assistant identity: PAIOS by Puzzak (GitHub repo: Puzzaks/PAIOS). '
                'Fix ONLY the invalid argument(s) according to the server error and return ONLY raw JSON: '
                '{"tool":"$selectedTool","arguments":{...}}. No markdown or commentary.',
            prompt: 'User request: $userRequest\n'
                'Tool: ${selectedToolDef.toCompactSchemaLine()}\n'
                'Previous arguments: ${jsonEncode(selectedArgs)}\n'
                'Error returned by server: $errorExcerpt',
          );
          if (isCancelled?.call() == true) {
            return cancelledResult(
              toolName: selectedTool,
              arguments: selectedArgs,
            );
          }
          final parsedRepairArgs = _parseRepairArgs(repairRaw, selectedToolDef);
          if (parsedRepairArgs != null) {
            final repairedArgs =
                selectedToolDef.sanitizeArguments(parsedRepairArgs);
            if (_canonicalJson(repairedArgs) != _canonicalJson(selectedArgs)) {
              final retriedResult = await client.callToolDetailed(
                activeServer,
                toolName: selectedTool,
                arguments: repairedArgs,
                sessionId: activeSessionId,
                closeSessionOnComplete: false,
              );
              callResult = retriedResult;
              activeServer = retriedResult.updatedServer;
              activeSessionId = retriedResult.sessionId ?? activeSessionId;
              selectedArgs = repairedArgs;
              callError = null;
            }
          }
        } catch (_) {
          // Gracefully fall back to the original tool result or error.
        }
      }
    } finally {
      if (activeSessionId != null && activeSessionId.trim().isNotEmpty) {
        await client.closeSession(activeServer, activeSessionId);
      }
    }

    if (callError != null) {
      return McpPipelineResult(
        toolName: selectedTool,
        arguments: selectedArgs,
        rawResponse: '',
        distilledResponse: '',
        wasDistilled: false,
        chunksProcessed: 0,
        error: callError.toString(),
      );
    }

    final rawResponse = callResult?.text ?? '';

    final slimmed = McpClientService.slimMcpResponse(
      rawResponse,
      preferredLocale: preferredLocale,
    );

    if (slimmed.length <= distillThresholdChars) {
      return McpPipelineResult(
        toolName: selectedTool,
        arguments: selectedArgs,
        rawResponse: rawResponse,
        distilledResponse: slimmed,
        wasDistilled: false,
        chunksProcessed: 0,
      );
    }

    // Optional Map-Reduce Distiller
    if (isCancelled?.call() == true) {
      return cancelledResult(toolName: selectedTool, arguments: selectedArgs);
    }
    onStatus?.call('Distilling response…');
    final chunks = _splitIntoChunks(
      slimmed,
      chunkSizeChars: chunkSizeChars,
      maxChunks: maxChunks,
    );

    final extracts = <String>[];
    for (var i = 0; i < chunks.length; i++) {
      if (isCancelled?.call() == true) {
        return cancelledResult(toolName: selectedTool, arguments: selectedArgs);
      }
      onStatus?.call('Distilling chunk ${i + 1}/${chunks.length}…');
      try {
        final extract = await runModel(
          systemInstruction:
              'Extract only the factual details relevant to the user request in <= 110 words. Keep URLs, numbers, and names exact.',
          prompt:
              'User request: $userRequest\n\nData chunk ${i + 1}/${chunks.length}:\n${chunks[i]}',
        );
        final cleaned = extract.trim();
        if (cleaned.isNotEmpty) {
          extracts.add(cleaned);
        }
      } catch (_) {
        // Continue processing remaining chunks even if one fails.
      }
    }

    final combined = extracts.isNotEmpty
        ? extracts.join('\n\n')
        : slimmed.substring(0, min(slimmed.length, distillThresholdChars));

    return McpPipelineResult(
      toolName: selectedTool,
      arguments: selectedArgs,
      rawResponse: rawResponse,
      distilledResponse: combined,
      wasDistilled: true,
      chunksProcessed: chunks.length,
    );
  }

  static final RegExp _nonCorrectableErrorPattern = RegExp(
    r'\b(?:rate\s*limit|too\s+many\s+requests|429|401|403|unauthorized|forbidden|'
    r'timeout|timed\s+out|deadline\s+exceeded|500|502|503|504|'
    r'internal\s+server\s+error|bad\s+gateway|service\s+unavailable|'
    r'network\s+error|socketexception|connection\s+refused|connection\s+reset|'
    r'failed\s+host\s+lookup)\b',
    caseSensitive: false,
  );

  static final RegExp _correctableErrorPattern = RegExp(
    r'(?:invalid\s+[\w.-]+\s+format|expected\s+format|invalid\s+format|'
    r'missing\s+required|'
    r'missing\s+(?:argument|arguments|param|params|parameter|parameters|field|property)|'
    r'invalid\s+(?:argument|arguments|param|params|parameter|parameters|input|value|type|schema)|'
    r'required\s+(?:property|field|parameter|argument)|'
    r'(?:unknown|unexpected|unrecognized)\s+(?:key|keys|argument|param|parameter|property|field)|'
    r'validation\s+error|schema\s+(?:error|validation|mismatch)|input\s+validation|'
    r'bad\s+request|malformed|parse\s+error|-32602|'
    r'must\s+be\s+(?:a|an|one\s+of|in\s+the\s+format|formatted|valid)|'
    r'expected\s+(?:string|number|integer|boolean|array|object))',
    caseSensitive: false,
  );

  /// Returns `true` when [responseText] looks like an actionable argument,
  /// format, schema, or validation error that a 1-shot argument repair turn can
  /// fix, and `false` for non-correctable infrastructure/auth/rate-limit/not-found
  /// errors or normal tool payloads.
  @visibleForTesting
  static bool looksLikeCorrectableToolError(String responseText) {
    final trimmed = responseText.trim();
    if (trimmed.isEmpty || trimmed.length > 1500) {
      return false;
    }
    if (_nonCorrectableErrorPattern.hasMatch(trimmed)) {
      return false;
    }
    return _correctableErrorPattern.hasMatch(trimmed);
  }

  /// Extracts repaired arguments JSON from the self-healing retry turn, accepting either wrapped or bare objects.
  static Map<String, dynamic>? _parseRepairArgs(
    String rawOutput,
    McpToolDefinition tool,
  ) {
    final jsonMap = _extractFirstJsonObject(rawOutput);
    if (jsonMap == null) return null;

    final rawArgs = jsonMap['arguments'] ?? jsonMap['args'];
    if (rawArgs is Map) {
      return Map<String, dynamic>.from(rawArgs);
    }

    // Fallback when a small model returns the bare arguments object directly.
    if (!jsonMap.containsKey('tool') && !jsonMap.containsKey('name')) {
      final props = tool.inputSchema['properties'];
      if (props is Map && jsonMap.keys.any(props.containsKey)) {
        return Map<String, dynamic>.from(jsonMap);
      }
    }
    return null;
  }

  static String _clampText(String text, int maxChars) {
    final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.length <= maxChars) return normalized;
    return '${normalized.substring(0, maxChars - 1).trimRight()}…';
  }

  static String _canonicalJson(dynamic value) {
    if (value is Map) {
      final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
      final sortedMap = <String, dynamic>{
        for (final key in sortedKeys) key: _canonicalizeValue(value[key]),
      };
      return jsonEncode(sortedMap);
    }
    return jsonEncode(_canonicalizeValue(value));
  }

  static dynamic _canonicalizeValue(dynamic value) {
    if (value is Map) {
      final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
      return <String, dynamic>{
        for (final key in sortedKeys) key: _canonicalizeValue(value[key]),
      };
    }
    if (value is List) {
      return value.map(_canonicalizeValue).toList();
    }
    return value;
  }

  static bool _hasSchemaProperties(McpToolDefinition tool) {
    final props = tool.inputSchema['properties'];
    return props is Map && props.isNotEmpty;
  }

  /// Parses the Stage 1 router's JSON response and validates the chosen tool name against enabled tools.
  static ({String tool, Map<String, dynamic> arguments})? _parseRouterJson(
    String rawOutput, {
    required List<McpToolDefinition> shortlisted,
    required List<McpToolDefinition> allEnabled,
  }) {
    final jsonMap = _extractFirstJsonObject(rawOutput);
    if (jsonMap == null) {
      return null;
    }

    final requestedName = (jsonMap['tool'] ?? jsonMap['name'] ?? '')
        .toString()
        .trim();
    if (requestedName.isEmpty) {
      return null;
    }

    final validNames = <String>{
      for (final t in shortlisted) t.name,
      for (final t in allEnabled) t.name,
    };

    if (!validNames.contains(requestedName)) {
      return null;
    }

    final rawArgs = jsonMap['arguments'] ?? jsonMap['args'];
    final resolvedArgs = rawArgs is Map
        ? Map<String, dynamic>.from(rawArgs)
        : const <String, dynamic>{};

    return (tool: requestedName, arguments: resolvedArgs);
  }

  static const Set<String> _commonStringParamKeys = <String>{
    'query',
    'q',
    'search',
    'request',
    'topic',
    'prompt',
    'keyword',
    'name',
    'text',
  };

  static List<String> _requiredKeys(McpToolDefinition tool) {
    final rawRequired = tool.inputSchema['required'];
    if (rawRequired is! List) return const <String>[];
    return rawRequired
        .map((e) => e.toString().trim())
        .where((k) => k.isNotEmpty)
        .toList(growable: false);
  }

  static bool _isStringProperty(McpToolDefinition tool, String key) {
    final props = tool.inputSchema['properties'];
    if (props is! Map) return false;
    final propDef = props[key];
    if (propDef is! Map) return false;
    final rawType = propDef['type'];
    if (rawType == null) return false;
    if (rawType is String) {
      return rawType.trim().toLowerCase() == 'string';
    }
    if (rawType is List) {
      return rawType.any((t) => t.toString().trim().toLowerCase() == 'string');
    }
    return false;
  }

  static String _sanitizeLogSnippet(String text, {int maxChars = 160}) {
    final sanitized = text
        .replaceAll(RegExp(r'[\x00-\x1F\x7F]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (sanitized.isEmpty) return '<empty>';
    if (sanitized.length <= maxChars) return sanitized;
    return '${sanitized.substring(0, maxChars - 1).trimRight()}…';
  }

  /// Fallback when small-model router JSON fails: rescues plain-text tool mentions or trivial single-arg shortlisted tools.
  static ({String tool, Map<String, dynamic> arguments, String strategy})?
      _rescueRouterSelection(
    String rawOutput, {
    required String userRequest,
    required List<McpToolDefinition> shortlisted,
    required List<McpToolDefinition> allEnabled,
  }) {
    final trimmedRequest = userRequest.trim();

    // 1. Plain-text tool-name rescue: look for an exact word-boundary mention
    //    of a shortlisted (or enabled) tool name in the raw router output.
    if (rawOutput.trim().isNotEmpty) {
      final seen = <String>{};
      final orderedCandidates = <McpToolDefinition>[
        for (final t in shortlisted)
          if (seen.add(t.name)) t,
        for (final t in allEnabled)
          if (seen.add(t.name)) t,
      ];

      for (final tool in orderedCandidates) {
        if (tool.name.trim().isEmpty) continue;
        final pattern = RegExp(
          '(?<![A-Za-z0-9_-])${RegExp.escape(tool.name)}(?![A-Za-z0-9_-])',
        );
        if (pattern.hasMatch(rawOutput)) {
          final reqKeys = _requiredKeys(tool);
          Map<String, dynamic> args = const <String, dynamic>{};
          if (reqKeys.length == 1 && _isStringProperty(tool, reqKeys.first)) {
            args = <String, dynamic>{reqKeys.first: trimmedRequest};
          } else if (reqKeys.length > 1) {
            final stringReqKeys = reqKeys
                .where((k) => _isStringProperty(tool, k))
                .toList(growable: false);
            final preferred = stringReqKeys
                .where((k) => _commonStringParamKeys.contains(k.toLowerCase()))
                .toList(growable: false);
            if (preferred.length == 1) {
              args = <String, dynamic>{preferred.first: trimmedRequest};
            } else if (stringReqKeys.length == 1) {
              args = <String, dynamic>{stringReqKeys.first: trimmedRequest};
            }
          }
          return (
            tool: tool.name,
            arguments: args,
            strategy: 'plain-text-mention',
          );
        }
      }
    }

    // 2. Lexical shortlist fallback: if the top shortlisted tool requires no
    //    arguments or exactly 1 required string argument, invoke it directly.
    if (shortlisted.isNotEmpty) {
      final topTool = shortlisted.first;
      final reqKeys = _requiredKeys(topTool);
      if (reqKeys.isEmpty) {
        return (
          tool: topTool.name,
          arguments: const <String, dynamic>{},
          strategy: 'lexical-shortlist-no-args',
        );
      }
      if (reqKeys.length == 1 && _isStringProperty(topTool, reqKeys.first)) {
        return (
          tool: topTool.name,
          arguments: <String, dynamic>{reqKeys.first: trimmedRequest},
          strategy: 'lexical-shortlist-single-string',
        );
      }
    }

    return null;
  }

  static Map<String, dynamic>? _extractFirstJsonObject(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;

    // Prefer markdown fenced code block contents first if present.
    final fenceMatches =
        RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false)
            .allMatches(trimmed);
    for (final match in fenceMatches) {
      final block = match.group(1)?.trim() ?? '';
      if (block.isEmpty) continue;
      final fromBlock = _scanFirstJsonMap(block);
      if (fromBlock != null) return fromBlock;
    }

    return _scanFirstJsonMap(trimmed);
  }

  /// Scans `cleaned` for the first balanced JSON object while respecting string escapes.
  static Map<String, dynamic>? _scanFirstJsonMap(String cleaned) {
    try {
      final decoded = jsonDecode(cleaned);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Fall through to balanced brace extraction.
    }

    var searchFrom = 0;
    while (searchFrom < cleaned.length) {
      final start = cleaned.indexOf('{', searchFrom);
      if (start == -1) break;

      int depth = 0;
      bool inString = false;
      bool escaped = false;
      int? end;
      for (var i = start; i < cleaned.length; i++) {
        final ch = cleaned[i];
        if (escaped) {
          escaped = false;
          continue;
        }
        if (inString) {
          if (ch == r'\') {
            escaped = true;
          } else if (ch == '"') {
            inString = false;
          }
          continue;
        }
        if (ch == '"') {
          inString = true;
        } else if (ch == '{') {
          depth++;
        } else if (ch == '}') {
          depth--;
          if (depth == 0) {
            end = i;
            break;
          }
        }
      }

      if (end != null) {
        final slice = cleaned.substring(start, end + 1);
        try {
          final decoded = jsonDecode(slice);
          if (decoded is Map) {
            return Map<String, dynamic>.from(decoded);
          }
        } catch (_) {
          // Continue scanning for subsequent balanced `{...}` blocks.
        }
      }
      searchFrom = start + 1;
    }
    return null;
  }

  /// Splits large tool responses into at most `maxChunks` newline- or space-aligned slices for map-reduce distillation.
  static List<String> _splitIntoChunks(
    String text, {
    required int chunkSizeChars,
    required int maxChunks,
  }) {
    if (text.isEmpty || chunkSizeChars <= 0 || maxChunks <= 0) {
      return const <String>[];
    }

    final chunks = <String>[];
    var offset = 0;

    while (offset < text.length && chunks.length < maxChunks) {
      final remaining = text.length - offset;
      if (remaining <= chunkSizeChars) {
        final tail = text.substring(offset).trim();
        if (tail.isNotEmpty) chunks.add(tail);
        break;
      }

      var end = offset + chunkSizeChars;
      final minBreak = offset + (chunkSizeChars * 3 ~/ 4);
      final newlineIdx = text.lastIndexOf('\n', end);
      if (newlineIdx >= minBreak) {
        end = newlineIdx + 1;
      } else {
        final spaceIdx = text.lastIndexOf(' ', end);
        if (spaceIdx >= minBreak) {
          end = spaceIdx + 1;
        }
      }

      final part = text.substring(offset, end).trim();
      if (part.isNotEmpty) {
        chunks.add(part);
      }
      offset = end;
    }

    return chunks;
  }
}
