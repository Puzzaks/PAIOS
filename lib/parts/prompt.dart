import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:collection/collection.dart';
import 'package:m3x_mesh/m3x_mesh.dart';

/// Builds bounded system prompts, tool schemas, chat history blocks, and continuation prompts
/// tailored for both Android AICore and local GGUF inference budgets.
class Prompt{
  DeepCollectionEquality mapEquality = const DeepCollectionEquality();
  Map appInfo = {};
  String ghUrl = "";

  Prompt._internal(this.ghUrl,);
  factory Prompt({required String ghUrl}){
    return Prompt._internal(ghUrl);
  }

  /// Fetches app name and version from `PackageInfo`, falling back to `'PAIOS'` on timeout/error.
  Future<Map> getAppData({PackageInfo? packageInfo}) async {
    try {
      final info = packageInfo ??
          await PackageInfo.fromPlatform().timeout(const Duration(seconds: 3));
      return {
        "version": info.version,
        "name": info.appName,
      };
    } catch (_) {
      return {
        "version": "",
        "name": "PAIOS",
      };
    }
  }

  /// Populates `appInfo` metadata used for `%appname%` and `%appversion%` template placeholders.
  Future<void> initialize({PackageInfo? packageInfo}) async {
    appInfo = await getAppData(packageInfo: packageInfo);
  }

  static const String _attachedImageCue =
      '[An image is attached directly to this message and you can already see it. Answer directly in plain text — never call a tool or output JSON to inspect the image.]';
  static const int defaultContinuationTailChars = 450;
  static const int defaultContinuationPersonaChars = 240;
  static const int defaultContinuationQuestionChars = 220;

  static String _replacePlaceholders(
    String template,
    Map modelInfo,
    Map appInfo,
    String ghUrl,
  ) {
    return template
        .replaceAll("%modelversion%", modelInfo["version"] ?? "Unknown")
        .replaceAll("%devname%", "Puzzak")
        .replaceAll("%appname%", appInfo["name"] ?? "PAIOS")
        .replaceAll("%appversion%", appInfo["version"] ?? "")
        .replaceAll("%ghrepolink%", ghUrl)
        .replaceAll(RegExp(r'%\w+%'), '');
  }

  /// Truncates `text` to at most `maxChars`, preferring a whitespace boundary in the last 40%.
  static String boundHeadAtBoundary(
    String text,
    int maxChars, {
    bool appendEllipsis = true,
  }) {
    final trimmed = text.trim();
    if (maxChars <= 0 || trimmed.isEmpty) return "";
    if (trimmed.length <= maxChars) return trimmed;
    final cut = trimmed.substring(0, maxChars);
    final lastBreak = cut.lastIndexOf(RegExp(r'[\s\n]'));
    final clean = lastBreak >= (maxChars * 0.6).floor()
        ? cut.substring(0, lastBreak).trimRight()
        : cut.trimRight();
    return appendEllipsis ? "$clean..." : clean;
  }

  /// Bounds [text] to at most [maxChars] from the end, advancing the start to
  /// a nearby line or word boundary while keeping the exact trailing characters intact.
  static String boundTailAtBoundary(
    String text, {
    int maxChars = defaultContinuationTailChars,
  }) {
    if (maxChars <= 0 || text.isEmpty) return "";
    if (text.length <= maxChars) return text;
    final tail = text.substring(text.length - maxChars);
    final searchLimit = tail.length ~/ 3 < 96 ? tail.length ~/ 3 : 96;
    for (int i = 0; i < searchLimit; i++) {
      final ch = tail[i];
      if (ch == '\n' || ch == ' ' || ch == '\t') {
        int nextIdx = i + 1;
        while (nextIdx < tail.length &&
            (tail[nextIdx] == ' ' || tail[nextIdx] == '\t')) {
          nextIdx++;
        }
        if (nextIdx < tail.length) {
          return tail.substring(nextIdx);
        }
      }
    }
    return tail;
  }

  static const int defaultMaxHistoryChars = 2800;
  static const int defaultMaxToolSchemaChars = 3500;
  static const int _maxHistoricalMessageChars = 1000;
  static const int _maxActiveToolResultChars = 1200;
  static const int _maxHistoricalToolSummaryChars = 120;

  static bool _isToolCallJsonMessage(String text) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('```')) return false;
    return RegExp(
      r'''["'](?:tool|method)["']\s*:|["']action["']\s*:\s*["']tool(?:_)?call["']''',
      caseSensitive: false,
    ).hasMatch(trimmed);
  }

  static bool _isToolResultMessage(String text) {
    final trimmed = text.trimLeft();
    return trimmed.startsWith('[TOOL RESULT:') ||
        trimmed.startsWith('[TOOL ERROR');
  }

  /// Serializes a JSON-Schema `parameters` object into a compact `{arg?: type}` signature.
  static String _compactToolSchema(Map<String, dynamic> parameters) {
    final rawProps = parameters['properties'];
    if (rawProps is! Map || rawProps.isEmpty) {
      return '{}';
    }
    final Set<String> requiredSet = <String>{
      if (parameters['required'] is List)
        for (final r in parameters['required'] as List) r.toString(),
    };
    final List<String> parts = <String>[];
    rawProps.forEach((key, value) {
      final propName = key.toString();
      final bool isRequired =
          requiredSet.isEmpty ? false : requiredSet.contains(propName);
      String typeStr = 'any';
      if (value is Map) {
        final rawEnum = value['enum'];
        if (rawEnum is List && rawEnum.isNotEmpty && rawEnum.length <= 4) {
          typeStr = rawEnum.map((e) => e.toString()).join('|');
        } else {
          final rawType = value['type']?.toString() ?? 'any';
          if (rawType == 'array' && value['items'] is Map) {
            final itemType = (value['items'] as Map)['type']?.toString();
            typeStr = itemType != null ? 'array<$itemType>' : 'array';
          } else {
            typeStr = rawType;
          }
        }
      }
      parts.add('$propName${isRequired ? '' : '?'}: $typeStr');
    });
    return '{${parts.join(', ')}}';
  }

  /// Selects newest-first history lines within `maxHistoryChars`, preserving active tool-turn chains
  /// while compacting older tool calls/results and avoiding orphaned leading assistant turns.
  List<String> _buildBoundedHistoryLines(
    List chatlog, {
    required int maxHistoryChars,
    required bool compactHistoryTools,
  }) {
    if (chatlog.isEmpty || maxHistoryChars <= 0) return const <String>[];

    // Identify trailing active tool-turn chain (User -> Gemini tool JSON -> System tool results)
    int activeChainStart = chatlog.length;
    if (compactHistoryTools) {
      final last = chatlog.last;
      final lastUser = last is Map ? last['user']?.toString() ?? '' : '';
      final lastMsg = last is Map ? last['message']?.toString() ?? '' : '';
      final bool hasActiveToolTail = lastUser == 'System' ||
          (lastUser == 'Gemini' && _isToolCallJsonMessage(lastMsg));
      if (hasActiveToolTail) {
        int idx = chatlog.length - 1;
        while (idx >= 0) {
          final item = chatlog[idx];
          if (item is! Map) break;
          final u = item['user']?.toString() ?? '';
          final m = item['message']?.toString() ?? '';
          if (u == 'System' ||
              (u == 'Gemini' && _isToolCallJsonMessage(m))) {
            activeChainStart = idx;
            idx--;
            continue;
          }
          if (u == 'User') {
            activeChainStart = idx;
          }
          break;
        }
      }
    }

    final List<({String user, String formatted})> reversedSelected =
        <({String user, String formatted})>[];
    int usedChars = 0;

    for (int i = chatlog.length - 1; i >= 0; i--) {
      final rawItem = chatlog[i];
      if (rawItem is! Map) continue;
      final String user = rawItem['user']?.toString() ?? '';
      final String rawMsg = rawItem['message']?.toString() ?? '';
      final bool isInActiveChain = i >= activeChainStart;

      String effectiveMsg = rawMsg;
      if (compactHistoryTools && !isInActiveChain) {
        if (user == 'Gemini' && _isToolCallJsonMessage(rawMsg)) {
          continue;
        }
        if (user == 'System' && _isToolResultMessage(rawMsg)) {
          final singleLine = rawMsg.replaceAll(RegExp(r'\s+'), ' ').trim();
          effectiveMsg = boundHeadAtBoundary(
            singleLine,
            _maxHistoricalToolSummaryChars,
          );
        }
      }

      if (isInActiveChain &&
          user == 'System' &&
          effectiveMsg.length > _maxActiveToolResultChars) {
        effectiveMsg = boundHeadAtBoundary(
          effectiveMsg,
          _maxActiveToolResultChars,
        );
      } else if (!(isInActiveChain && user == 'System') &&
          effectiveMsg.length > _maxHistoricalMessageChars) {
        effectiveMsg = boundHeadAtBoundary(
          effectiveMsg,
          _maxHistoricalMessageChars,
        );
      }

      final lineCopy = Map<String, dynamic>.from(rawItem)
        ..['message'] = effectiveMsg;
      String formatted = _formatHistoryLine(lineCopy);

      if (reversedSelected.isEmpty && formatted.length > maxHistoryChars) {
        final overflow = formatted.length - maxHistoryChars;
        final nextLen = effectiveMsg.length - overflow;
        if (nextLen > 40) {
          lineCopy['message'] = boundHeadAtBoundary(effectiveMsg, nextLen);
          formatted = _formatHistoryLine(lineCopy);
        }
      }

      if (reversedSelected.isNotEmpty &&
          usedChars + formatted.length > maxHistoryChars) {
        break;
      }

      reversedSelected.add((user: user, formatted: formatted));
      usedChars += formatted.length;
    }

    // Avoid starting the oldest retained turn with an orphaned Gemini reply if a
    // newer User turn is present.
    while (reversedSelected.length > 1 &&
        reversedSelected.last.user == 'Gemini') {
      final hasNewerUser = reversedSelected
          .take(reversedSelected.length - 1)
          .any((entry) => entry.user == 'User');
      if (!hasNewerUser) break;
      reversedSelected.removeLast();
    }

    return reversedSelected.reversed.map((e) => e.formatted).toList();
  }

  /// Formats a single chat history map into a timestamped markdown bullet with image annotations.
  String _formatHistoryLine(dynamic line) {
    final rawTime = line["time"]?.toString() ?? "";
    final epochMs = int.tryParse(rawTime);
    final timeStr = epochMs != null
        ? DateFormat('dd/MM/yyyy, HH:mm')
            .format(DateTime.fromMillisecondsSinceEpoch(epochMs))
        : rawTime;
    final imagePath = line["imagePath"]?.toString();
    final hasImage = imagePath != null && imagePath.trim().isNotEmpty;
    final imageDescription = line["imageDescription"]?.toString().trim();
    final hasDescription =
        imageDescription != null && imageDescription.isNotEmpty;
    final attachmentSuffix = hasDescription
        ? " [image attached: $imageDescription]"
        : (hasImage ? " [image attached]" : "");
    return "\n - ${line["user"]} ($timeStr) : ${line["message"]}$attachmentSuffix";
  }

  /// Rewrites Gemini Nano / AICore self-references when running on a local GGUF model.
  static String _applyLocalGgufIdentity(
    String text,
    String activeModelLabel,
  ) {
    final label = activeModelLabel.trim();
    if (label.isEmpty || text.trim().isEmpty) return text;
    if (_isDefaultPaiosSelfIntroPersona(text)) {
      return 'You are PAIOS, running locally on $label. Only mention your name or model if the user asks.';
    }
    return text
        .replaceAll(
          RegExp(r"Google'?s?\s+Gemini\s+Nano", caseSensitive: false),
          label,
        )
        .replaceAll(
          RegExp(r"Google'?s?\s+AI\s*Core(?:\s+service)?", caseSensitive: false),
          label,
        )
        .replaceAll(
          RegExp(r'\bGemini\s+Nano\b(?!\s+docs\b)', caseSensitive: false),
          label,
        );
  }

  String _resolveSystemInstructions(
    String userprompt,
    Map modelInfo, {
    String? activeModelLabel,
    bool isLocalGguf = false,
    bool isStructuredChat = false,
  }) {
    var resolved = _replacePlaceholders(userprompt, modelInfo, appInfo, ghUrl);
    if (isLocalGguf &&
        activeModelLabel != null &&
        activeModelLabel.trim().isNotEmpty) {
      resolved = _applyLocalGgufIdentity(resolved, activeModelLabel);
    }
    if (isLocalGguf || isStructuredChat) {
      return resolved;
    }
    return "## [SYSTEM INSTRUCTIONS]\n$resolved";
  }

  String _buildContextualData({
    required bool addTime,
    required bool shareLocale,
    required String currentLocale,
    bool isLocalGguf = false,
  }) {
    if (!addTime && !shareLocale) return "";
    String contextData = "\n\n### [CONTEXTUAL DATA]";
    if (addTime) {
      if (isLocalGguf) {
        contextData +=
            "\n - Current Date: ${DateFormat('yyyy-MM-dd').format(DateTime.now())}";
      } else {
        contextData +=
            "\n - Current Time: ${DateFormat('dd/MM/yyyy HH:mm:ss').format(DateTime.now())}";
      }
    }
    if (shareLocale) {
      contextData += "\n - Language: $currentLocale";
    }
    return contextData;
  }

  /// Renders the `[AVAILABLE TOOLS]` section with JSON call instructions within `schemaBudget`.
  String _buildAvailableToolsSection(
    List<M3xTool> tools, {
    required int schemaBudget,
    bool isLocalGguf = false,
  }) {
    final hasWikipediaTools = tools.any(
      (t) => t.name == 'wikipedia_summary' || t.name == 'wikipedia_details',
    );
    final hasMcpTools = tools.any((t) => t.app == 'paios_mcp');
    final hasAiCoreDocsTool = !isLocalGguf &&
        tools.any((t) => t.name == 'query_aicore_documentation');
    final toolsBuffer = StringBuffer()
      ..write("\n\n### [AVAILABLE TOOLS]")
      ..write(
        hasAiCoreDocsTool
            ? "\nUse a tool when the user asks for live, external, or domain-specific data or an app action covered below; otherwise reply directly in plain text. Never call query_aicore_documentation for facts the user shared in [CHAT HISTORY]."
            : "\nUse a tool when the user asks for live, external, or domain-specific data or an app action covered below; otherwise reply directly in plain text. Never call a tool for facts the user already shared in this conversation.",
      )
      ..write(
        '\nWhen calling a tool, start your reply immediately with { and respond with ONLY a raw JSON object using double quotes (NO introductory text, self-introduction, or explanation before {):',
      )
      ..write('\n{"tool": "<tool>", "app": "<app>", "args": {}}')
      ..write(
        '\nIf a tool takes no parameters, set "args": {} (never leave "args": empty).',
      )
      ..write(
        '\nAlways fill ALL required arguments in "args" (never leave empty "args": {} when parameters are required).',
      )
      ..write(
        hasWikipediaTools
            ? ' Prefer wikipedia_summary for general "What is X?" explanations; use wikipedia_details only when looking up a specific fact inside a Wikipedia article.'
            : '',
      )
      ..write(
        hasMcpTools
            ? ' Tools with app "paios_mcp" connect to Remote MCP (Model Context Protocol) tool servers. Prefer matching "paios_mcp" tools for live, up-to-date, or domain-specific queries covered by their description or topics instead of answering from memory.'
            : '',
      )
      ..write("\n\nTools:");
    int addedTools = 0;
    int entriesChars = 0;
    for (final tool in tools) {
      final appStr = tool.app != null ? ' (app: "${tool.app}")' : '';
      final singleLineDesc =
          tool.description.replaceAll(RegExp(r'\s+'), ' ').trim();
      final compactDesc = boundHeadAtBoundary(
        singleLineDesc,
        tool.app == 'paios_mcp' ? 180 : 120,
      );
      final compactArgs = _compactToolSchema(tool.parameters);
      final entry =
          "\n - ${tool.name}$appStr: $compactDesc | args: $compactArgs";
      if (addedTools > 0 && entriesChars + entry.length > schemaBudget) {
        break;
      }
      toolsBuffer.write(entry);
      entriesChars += entry.length;
      addedTools++;
    }
    return toolsBuffer.toString();
  }

  /// Assembles the full prompt (system instructions, context, guidelines, tools, and history)
  /// respecting `ignoreContext`, `ignoreInstructions`, blank-prompt mode, and character budgets.
  Future<String> generate(
    String userprompt,
    List chatlog,
    Map modelInfo, {
    bool addTime = false,
    bool shareLocale = false,
    String currentLocale = "en",
    bool ignoreInstructions = false,
    bool ignoreContext = false,
    List<M3xTool>? tools,
    bool includeTools = true,
    bool hasAttachedImage = false,
    int? maxHistoryChars,
    int? maxToolSchemaChars,
    bool compactHistoryTools = true,
    String? activeModelLabel,
    bool isLocalGguf = false,
  }) async {
    // Used only for title generation — skip everything
    if (ignoreContext) return "";

    final int historyBudget = maxHistoryChars ?? defaultMaxHistoryChars;
    final int schemaBudget = maxToolSchemaChars ?? defaultMaxToolSchemaChars;

    // ignoreInstructions: bare conversation wrapper only (no system prompt)
    if (ignoreInstructions) {
      if (chatlog.isEmpty && !hasAttachedImage) return "";
      String bare = "You are having a conversation with the User.\n"
          "Reply directly with your answer without prepending \"Gemini\" or a timestamp.";
      final historyLines = _buildBoundedHistoryLines(
        chatlog,
        maxHistoryChars: historyBudget,
        compactHistoryTools: compactHistoryTools,
      );
      if (historyLines.isNotEmpty) {
        bare += "\n\n### [CHAT HISTORY]";
        for (final line in historyLines) {
          bare += line;
        }
      }
      if (hasAttachedImage) {
        bare += "\n\n$_attachedImageCue";
      }
      return bare;
    }

    // ── Blank / Minimal System Prompt (zero hidden persona or guidelines) ────
    if (userprompt.trim().isEmpty) {
      final List<String> sections = <String>[];

      final contextualData = _buildContextualData(
        addTime: addTime,
        shareLocale: shareLocale,
        currentLocale: currentLocale,
        isLocalGguf: isLocalGguf,
      ).trimLeft();
      if (contextualData.isNotEmpty) {
        sections.add(contextualData);
      }

      if (includeTools && tools != null && tools.isNotEmpty) {
        sections.add(
          _buildAvailableToolsSection(
            tools,
            schemaBudget: schemaBudget,
            isLocalGguf: isLocalGguf,
          ).trimLeft(),
        );
      }

      final historyLines = _buildBoundedHistoryLines(
        chatlog,
        maxHistoryChars: historyBudget,
        compactHistoryTools: compactHistoryTools,
      );
      if (historyLines.isNotEmpty) {
        final historyBuf = StringBuffer("### [CHAT HISTORY]");
        for (final line in historyLines) {
          historyBuf.write(line);
        }
        sections.add(historyBuf.toString());
      }

      if (hasAttachedImage) {
        sections.add(_attachedImageCue);
      }

      return sections.join("\n\n");
    }

    // ── 1. System instructions block ─────────────────────────────────────────
    String output = _resolveSystemInstructions(
      userprompt,
      modelInfo,
      activeModelLabel: activeModelLabel,
      isLocalGguf: isLocalGguf,
      isStructuredChat: isLocalGguf,
    );

    // ── 2. Optional contextual data ──────────────────────────────────────────
    output += _buildContextualData(
      addTime: addTime,
      shareLocale: shareLocale,
      currentLocale: currentLocale,
      isLocalGguf: isLocalGguf,
    );

    // ── 3. Positive guidelines ───────────────────────────────────────────────
    final List<String> guidelines = [
      "Respond naturally, clearly, and completely.",
      "Stay truthful; say when you do not know something instead of guessing.",
      if (!isLocalGguf)
        "Never echo internal bracketed section headers (like ## [SYSTEM INSTRUCTIONS] or ### [CHAT HISTORY]) verbatim; explain how you work in plain words.",
    ];
    final bool hasActiveToolResult = chatlog.isNotEmpty &&
        chatlog.last is Map &&
        chatlog.last['user']?.toString() == 'System' &&
        _isToolResultMessage(chatlog.last['message']?.toString() ?? '');
    if (hasActiveToolResult) {
      guidelines.add(
        "When summarizing a tool result, ONLY report names, facts, numbers, and URLs that explicitly appear in the tool output. If the tool result is empty, errored, or missing what the user asked for, say so clearly and NEVER invent URLs, repositories, or facts.",
      );
    }
    if (hasAttachedImage) {
      guidelines.add(
        "An image is attached directly to this message and you can already see it. Answer directly in plain text — never call a tool or output JSON to inspect the image.",
      );
    }
    if (shareLocale) {
      guidelines.add(
        "Respond in $currentLocale unless the user asks for another language.",
      );
    }
    if (addTime) {
      guidelines.add(
        isLocalGguf
            ? "Use Current Date from [CONTEXTUAL DATA] when the user asks about today's date."
            : "Use Current Time from [CONTEXTUAL DATA] when the user asks about the current date or time.",
      );
    }
    output += "\n\n## [GUIDELINES]";
    for (final line in guidelines) {
      output += "\n - $line";
    }

    // ── 4. Available tools (only when enabled and non-empty) ─────────────────
    if (includeTools && tools != null && tools.isNotEmpty) {
      output += _buildAvailableToolsSection(
        tools,
        schemaBudget: schemaBudget,
        isLocalGguf: isLocalGguf,
      );
    }

    // ── 5. Chat history ───────────────────────────────────────────────────────
    final historyLines = _buildBoundedHistoryLines(
      chatlog,
      maxHistoryChars: historyBudget,
      compactHistoryTools: compactHistoryTools,
    );
    if (historyLines.isNotEmpty) {
      output += "\n\n### [CHAT HISTORY]"
          "\n - Use history for context and focus on the user's latest message.";
      for (final line in historyLines) {
        output += line;
      }
    }

    if (hasAttachedImage) {
      output += "\n\n$_attachedImageCue";
    }

    return output;
  }

  static final RegExp _trailingWordCharRegex = RegExp(
    r'[\p{L}\p{N}]$',
    unicode: true,
  );

  /// If [text] ends inside a letter/digit sequence (no trailing whitespace or
  /// punctuation) and whitespace appears within [maxTrimChars] from the end,
  /// returns `(completeTail, partialToken)` where `completeTail` ends right
  /// after that whitespace and `partialToken` is the trailing token.
  static ({String completeTail, String partialToken})? splitTrailingPartialWord(
    String text, {
    int maxTrimChars = 28,
  }) {
    if (text.isEmpty || !_trailingWordCharRegex.hasMatch(text)) {
      return null;
    }
    final minIndex = text.length > maxTrimChars ? text.length - maxTrimChars : 0;
    for (int i = text.length - 1; i >= minIndex; i--) {
      final ch = text[i];
      if (ch == ' ' || ch == '\t' || ch == '\n') {
        final splitPos = i + 1;
        if (splitPos < text.length && i > 0) {
          return (
            completeTail: text.substring(0, splitPos),
            partialToken: text.substring(splitPos),
          );
        }
        return null;
      }
    }
    return null;
  }

  static bool _isDefaultPaiosSelfIntroPersona(String persona) {
    final normalized = persona.trim().toLowerCase();
    if (normalized.isEmpty) return true;
    if (normalized == 'you are paios.' || normalized == 'you are paios') {
      return true;
    }
    return (normalized.contains('you are paios') ||
            normalized.contains('you are %appname%')) &&
        (normalized.contains('assistant') ||
            normalized.contains('puzzak') ||
            normalized.contains('on-device') ||
            normalized.contains('running locally on'));
  }

  /// Builds a compact app-grouped summary of [tools] for continuation prompts so
  /// multi-round continuations retain full visibility of all available apps and tools.
  static String? buildCompactToolsSummary(
    List<M3xTool>? tools, {
    int maxChars = 550,
  }) {
    if (tools == null || tools.isEmpty) return null;
    final grouped = <String, List<String>>{};
    for (final tool in tools) {
      final app = (tool.app ?? 'paios').trim();
      final key = app.isEmpty ? 'paios' : app;
      final list = grouped.putIfAbsent(key, () => <String>[]);
      if (!list.contains(tool.name)) {
        list.add(tool.name);
      }
    }
    if (grouped.isEmpty) return null;
    final summary = grouped.entries
        .map((e) => '${e.key} (${e.value.join(', ')})')
        .join('; ');
    final bounded = boundHeadAtBoundary(
      summary,
      maxChars,
      appendEllipsis: false,
    );
    return bounded.isEmpty ? null : bounded;
  }

  /// Builds a compact system prompt for silent continuation of a truncated response.
  ///
  /// Keeps persona, question, and partial response strictly bounded (tail-only)
  /// so tight-budget models like Gemini Nano v3 retain maximum output headroom
  /// across multiple continuation rounds.
  Future<String> generateContinuation(
    String userprompt,
    Map modelInfo,
    String partialText,
    String originalQuestion, {
    bool addTime = false,
    bool shareLocale = false,
    String currentLocale = "en",
    int maxPartialChars = defaultContinuationTailChars,
    int maxPersonaChars = defaultContinuationPersonaChars,
    int maxQuestionChars = defaultContinuationQuestionChars,
    String? toolsSummary,
    String? activeModelLabel,
    bool isLocalGguf = false,
  }) async {
    var resolvedPersona = _replacePlaceholders(
      userprompt,
      modelInfo,
      appInfo,
      ghUrl,
    );
    if (isLocalGguf &&
        activeModelLabel != null &&
        activeModelLabel.trim().isNotEmpty) {
      resolvedPersona = _applyLocalGgufIdentity(
        resolvedPersona,
        activeModelLabel,
      );
    }
    final boundedPersona = _isDefaultPaiosSelfIntroPersona(resolvedPersona)
        ? ""
        : boundHeadAtBoundary(
            resolvedPersona,
            maxPersonaChars,
            appendEllipsis: false,
          );
    final boundedToolsSummary = toolsSummary == null
        ? ""
        : boundHeadAtBoundary(
            toolsSummary.replaceAll(RegExp(r'\s+'), ' ').trim(),
            550,
            appendEllipsis: false,
          );
    final boundedQuestion = boundHeadAtBoundary(
      originalQuestion,
      maxQuestionChars,
      appendEllipsis: false,
    );
    final boundedTail = boundTailAtBoundary(
      partialText,
      maxChars: maxPartialChars,
    );

    final trimmedPartial = partialText.trimLeft();
    final isJsonDraft = trimmedPartial.startsWith('{') ||
        trimmedPartial.startsWith('```json') ||
        RegExp(r'^```(?:json)?\s*\{', caseSensitive: false)
            .hasMatch(trimmedPartial) ||
        (trimmedPartial.contains('"tool"') &&
            (trimmedPartial.contains('"args"') ||
                trimmedPartial.contains('"action"')));
    final partialSplit =
        isJsonDraft ? null : splitTrailingPartialWord(boundedTail);

    final buffer = StringBuffer("## [CONTINUATION]\n");
    if (boundedPersona.isNotEmpty) {
      buffer.writeln("Style: $boundedPersona");
    }
    if (shareLocale && currentLocale.trim().isNotEmpty) {
      buffer.writeln("Language: ${currentLocale.trim()}.");
    }
    if (addTime) {
      buffer.writeln(
        isLocalGguf
            ? "Current Date: ${DateFormat('yyyy-MM-dd').format(DateTime.now())}"
            : "Current Time: ${DateFormat('dd/MM/yyyy HH:mm:ss').format(DateTime.now())}",
      );
    }
    if (!isJsonDraft && boundedToolsSummary.isNotEmpty) {
      buffer.writeln("### [AVAILABLE APPS & TOOLS]");
      buffer.writeln(boundedToolsSummary);
    }
    if (boundedQuestion.isNotEmpty) {
      final singleLineTopic =
          boundedQuestion.replaceAll(RegExp(r'\s+'), ' ').trim();
      buffer.writeln('Topic: "$singleLineTopic"');
    }
    buffer.writeln("Partial answer tail:");
    buffer.writeln(boundedTail);
    buffer.write("Continue seamlessly from the exact end without repeating.");
    if (isJsonDraft) {
      buffer.write(
        " Do NOT prepend an ellipsis (...) or repeat words.",
      );
      buffer.write(
        " This is an incomplete JSON tool call: output ONLY the remaining valid JSON characters (and closing ``` if opened), with NO prose.",
      );
    } else if (partialSplit != null) {
      final completeTailCue = boundTailAtBoundary(
        partialSplit.completeTail,
        maxChars: 28,
      );
      buffer.write(
        ' Continue the full answer without \'...\' or restarting your intro. If "${partialSplit.partialToken}" was cut off, finish cleanly after "$completeTailCue".',
      );
    } else {
      buffer.write(
        " Continue the full answer seamlessly from the exact end without repeating earlier points, adding '...', or restarting your introduction.",
      );
    }
    return buffer.toString();
  }
}