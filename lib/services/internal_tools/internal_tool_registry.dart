import 'package:geminilocal/parts/translator.dart';

typedef OnlineCheckFn = Future<bool> Function();
typedef ReaderAgentFn = Future<String> Function(String text, String question);
typedef InternalHttpGetFn = Future<({int statusCode, String body})> Function(
  Uri uri,
);

/// Specification for a single internal PAIOS tool exposed to Gemini Nano / M3x Mesh.
class InternalToolSpec {
  final String name;
  final String moduleId;
  final String app;
  final String description;
  final Map<String, dynamic> parameters;
  final bool requiresInternet;

  const InternalToolSpec({
    required this.name,
    required this.moduleId,
    this.app = 'paios',
    required this.description,
    required this.parameters,
    required this.requiresInternet,
  });
}

/// Metadata for a toggleable internal PAIOS extension module in Settings > Extensions.
class InternalExtensionModule {
  final String id;
  final String title;
  final String description;
  final String? titleKey;
  final String? descriptionKey;
  final bool defaultEnabled;
  final bool requiresInternet;
  final List<InternalToolSpec> tools;

  const InternalExtensionModule({
    required this.id,
    required this.title,
    required this.description,
    this.titleKey,
    this.descriptionKey,
    required this.defaultEnabled,
    required this.requiresInternet,
    required this.tools,
  });

  String _resolveLocalized(Dictionary? dict, String? key, String fallback) {
    if (dict != null &&
        key != null &&
        key.isNotEmpty &&
        dict.dictionary.containsKey(dict.locale)) {
      final val = dict.value(key);
      if (val.isNotEmpty &&
          val != key &&
          !val.startsWith('!!!') &&
          val != 'Loading...') {
        return val;
      }
    }
    return fallback;
  }

  String localizedTitle([Dictionary? dict]) =>
      _resolveLocalized(dict, titleKey, title);

  String localizedDescription([Dictionary? dict]) =>
      _resolveLocalized(dict, descriptionKey, description);

  List<String> get toolNames => tools.map((t) => t.name).toList(growable: false);

  String get prefKey => InternalToolRegistry.prefKeyForModule(id);
  String get flutterPrefKey => InternalToolRegistry.flutterPrefKeyForModule(id);
}

/// Registry of PAIOS built-in extension modules, tool schemas, preference key
/// helpers, enablement lookup, and argument normalization.
abstract final class InternalToolRegistry {
  static const String moduleDocs = 'paios.docs';
  static const String moduleDevice = 'paios.device';
  static const String moduleWikipedia = 'paios.wikipedia';
  static const String moduleSearch = 'paios.search';
  static const String moduleWeather = 'paios.weather';
  static const String moduleHandoff = 'paios.handoff';

  static const String toolEscalateToCloud = 'escalate_to_cloud';

  /// Built-in always-available tool allowing on-device models to gracefully
  /// escalate tasks beyond local capabilities to Cloud Gemini instead of
  /// hallucinating.
  static const InternalToolSpec escalateToCloudToolSpec = InternalToolSpec(
    name: toolEscalateToCloud,
    moduleId: moduleHandoff,
    description:
        'Recommends handing off a task to Cloud Gemini when the request requires live web access, deep multi-step reasoning, or knowledge beyond on-device limits. Returns a structured handoff brief.',
    requiresInternet: false,
    parameters: {
      'type': 'object',
      'properties': {
        'reason': {
          'type': 'string',
          'description':
              'Brief explanation of why on-device execution is insufficient (e.g. "requires live web data", "exceeds local reasoning limit").',
        },
        'summary': {
          'type': 'string',
          'description':
              'Concise summary of the user request and relevant context to hand off to Cloud Gemini.',
        },
      },
      'required': ['reason', 'summary'],
    },
  );

  /// Always-available built-in core tools not gated by Settings > Extensions toggles.
  static const List<InternalToolSpec> coreTools = [
    escalateToCloudToolSpec,
  ];

  static String prefKeyForModule(String moduleId) =>
      'mesh_extension_${moduleId}_enabled';

  static String flutterPrefKeyForModule(String moduleId) =>
      'flutter.mesh_extension_${moduleId}_enabled';

  /// All toggleable internal PAIOS extension modules and their tool schemas.
  static const List<InternalExtensionModule> modules = [
    InternalExtensionModule(
      id: moduleDocs,
      titleKey: 'ext_mod_docs_title',
      descriptionKey: 'ext_mod_docs_desc',
      title: 'AICore Docs',
      description:
          'Offline & SWR search across Google ML Kit GenAI and AICore documentation.',
      defaultEnabled: true,
      requiresInternet: false,
      tools: [
        InternalToolSpec(
          name: 'query_aicore_documentation',
          moduleId: moduleDocs,
          description:
              'Searches official PAIOS, AICore, and Gemini Nano technical documentation. Never call for facts the user told you in chat history.',
          requiresInternet: false,
          parameters: {
            'type': 'object',
            'properties': {
              'query': {
                'type': 'string',
                'description':
                    'Search topic, PAIOS self-info question, device model, or error code (e.g. "who are you", "tell me about yourself", "PAIOS extensions", "token limits", "-101", "Pixel 9")',
              },
            },
            'required': ['query'],
          },
        ),
      ],
    ),
    InternalExtensionModule(
      id: moduleDevice,
      titleKey: 'ext_mod_device_title',
      descriptionKey: 'ext_mod_device_desc',
      title: 'Device & Battery',
      description: 'On-device battery level, charging state, and power status.',
      defaultEnabled: true,
      requiresInternet: false,
      tools: [
        InternalToolSpec(
          name: 'get_battery_status',
          moduleId: moduleDevice,
          description:
              'Checks device battery level, charging state, and power status. NEVER invoke this tool for questions about images, photos, screen icons, UI widgets, or visible apps.',
          requiresInternet: false,
          parameters: {
            'type': 'object',
            'properties': {},
          },
        ),
      ],
    ),
    InternalExtensionModule(
      id: moduleWikipedia,
      titleKey: 'ext_mod_wiki_title',
      descriptionKey: 'ext_mod_wiki_desc',
      title: 'Wikipedia',
      description:
          'Optional online Wikipedia article summaries and targeted section lookup.',
      defaultEnabled: false,
      requiresInternet: true,
      tools: [
        InternalToolSpec(
          name: 'wikipedia_summary',
          moduleId: moduleWikipedia,
          description:
              'Fetches a concise Wikipedia summary for a topic, person, place, or concept.',
          requiresInternet: true,
          parameters: {
            'type': 'object',
            'properties': {
              'query': {
                'type': 'string',
                'description': 'Article title or topic to look up',
              },
              'lang': {
                'type': 'string',
                'description': 'Two-letter Wikipedia language code (default "en")',
              },
            },
            'required': ['query'],
          },
        ),
        InternalToolSpec(
          name: 'wikipedia_details',
          moduleId: moduleWikipedia,
          description:
              'Searches a Wikipedia article for sections relevant to a specific question and extracts key facts.',
          requiresInternet: true,
          parameters: {
            'type': 'object',
            'properties': {
              'query': {
                'type': 'string',
                'description': 'Wikipedia article title or topic',
              },
              'question': {
                'type': 'string',
                'description': 'Specific question or detail to look for in the article',
              },
              'lang': {
                'type': 'string',
                'description': 'Two-letter Wikipedia language code (default "en")',
              },
            },
            'required': ['query', 'question'],
          },
        ),
      ],
    ),
    InternalExtensionModule(
      id: moduleSearch,
      titleKey: 'ext_mod_ddg_title',
      descriptionKey: 'ext_mod_ddg_desc',
      title: 'Web Search (SearXNG)',
      description:
          'Optional online web search via public or self-hosted SearXNG instances (with Wikipedia fallback).',
      defaultEnabled: false,
      requiresInternet: true,
      tools: [
        InternalToolSpec(
          name: 'web_search',
          moduleId: moduleSearch,
          description:
              'Search the live web for current events, facts, documentation, or URLs via SearXNG.',
          requiresInternet: true,
          parameters: {
            'type': 'object',
            'properties': {
              'query': {
                'type': 'string',
                'description': 'Search query for the web',
              },
            },
            'required': ['query'],
          },
        ),
      ],
    ),
    InternalExtensionModule(
      id: moduleWeather,
      titleKey: 'ext_mod_weather_title',
      descriptionKey: 'ext_mod_weather_desc',
      title: 'Weather (Open-Meteo)',
      description:
          'Optional online current conditions and 2-day forecast via Open-Meteo.',
      defaultEnabled: false,
      requiresInternet: true,
      tools: [
        InternalToolSpec(
          name: 'weather_forecast',
          moduleId: moduleWeather,
          description:
              'Fetches current weather conditions and a 2-day forecast for a city or location.',
          requiresInternet: true,
          parameters: {
            'type': 'object',
            'properties': {
              'location': {
                'type': 'string',
                'description': 'City or place name (e.g. "Kyiv", "London")',
              },
            },
            'required': ['location'],
          },
        ),
      ],
    ),
  ];

  /// Finds an internal extension module by its case-insensitive `id`.
  static InternalExtensionModule? moduleById(String id) {
    final normalized = id.trim().toLowerCase();
    for (final mod in modules) {
      if (mod.id == normalized) return mod;
    }
    return null;
  }

  /// Resolves the owning internal module for `toolName` (including legacy aliases).
  static InternalExtensionModule? moduleForTool(String toolName) {
    final normalized = toolName.trim().toLowerCase();
    if (normalized == 'duckduckgo_search') {
      return moduleById(moduleSearch);
    }
    for (final mod in modules) {
      for (final tool in mod.tools) {
        if (tool.name == normalized) return mod;
      }
    }
    return null;
  }

  static bool isInternalModuleId(String id) => moduleById(id) != null;

  static bool isInternalToolName(String toolName) {
    final normalized = toolName.trim().toLowerCase();
    for (final tool in coreTools) {
      if (tool.name == normalized) return true;
    }
    return moduleForTool(normalized) != null;
  }

  static bool defaultEnabledForModule(String moduleId) =>
      moduleById(moduleId)?.defaultEnabled ?? false;

  /// Resolves module enabled state using a generic boolean preference reader
  /// (compatible with both Hive and Android `FlutterSharedPreferences`).
  static bool isModuleEnabledFromLookup(
    String moduleId,
    bool? Function(String key) readBool,
  ) {
    final direct = readBool(prefKeyForModule(moduleId));
    if (direct != null) return direct;
    final prefixed = readBool(flutterPrefKeyForModule(moduleId));
    if (prefixed != null) return prefixed;
    return defaultEnabledForModule(moduleId);
  }

  /// Returns all tool specifications belonging to modules where `isEnabled` is `true`,
  /// optionally appending always-available [coreTools] when [includeCoreTools] is `true`.
  static List<InternalToolSpec> getEnabledToolSpecs(
    bool Function(String moduleId) isEnabled, {
    bool includeCoreTools = false,
  }) {
    final enabled = <InternalToolSpec>[];
    for (final mod in modules) {
      if (isEnabled(mod.id)) {
        enabled.addAll(mod.tools);
      }
    }
    if (includeCoreTools) {
      enabled.addAll(coreTools);
    }
    return enabled;
  }

  /// Normalizes common small-model argument aliases (e.g. `q`/`topic`/`title`/`subject`
  /// -> `query`) and fills missing `wikipedia_details` `question` from [fallbackQuestion].
  static Map<String, dynamic> normalizeToolArgs(
    String toolName,
    Map<String, dynamic> rawArgs, {
    String? fallbackQuestion,
  }) {
    final args = Map<String, dynamic>.from(rawArgs);
    String firstNonEmpty(List<String> keys) {
      for (final k in keys) {
        final v = args[k]?.toString().trim() ?? '';
        if (v.isNotEmpty) return v;
      }
      return '';
    }

    switch (toolName.trim()) {
      case 'query_aicore_documentation':
      case 'about_paios':
      case 'paios_info':
      case 'get_paios_info':
        if ((args['query']?.toString().trim() ?? '').isEmpty) {
          final alias = firstNonEmpty(
            const [
              'topic',
              'q',
              'question',
              'search',
              'subject',
              'title',
              'term',
              'name',
            ],
          );
          if (alias.isNotEmpty) {
            args['query'] = alias;
          } else if (fallbackQuestion != null &&
              fallbackQuestion.trim().isNotEmpty) {
            args['query'] = fallbackQuestion.trim();
          } else {
            args['query'] = 'PAIOS overview features';
          }
        }
        break;
      case 'wikipedia_summary':
      case 'wikipedia_details':
      case 'web_search':
      case 'duckduckgo_search':
        if ((args['query']?.toString().trim() ?? '').isEmpty) {
          final alias = firstNonEmpty(
            const ['q', 'topic', 'title', 'subject', 'search', 'term', 'name'],
          );
          if (alias.isNotEmpty) {
            args['query'] = alias;
          }
        }
        if (toolName.trim() == 'wikipedia_details' &&
            (args['question']?.toString().trim() ?? '').isEmpty) {
          final qAlias = firstNonEmpty(const ['ask', 'detail', 'prompt']);
          if (qAlias.isNotEmpty) {
            args['question'] = qAlias;
          } else if (fallbackQuestion != null &&
              fallbackQuestion.trim().isNotEmpty) {
            args['question'] = fallbackQuestion.trim();
          }
        }
        break;
      case 'weather_forecast':
        if ((args['location']?.toString().trim() ?? '').isEmpty) {
          final locAlias = firstNonEmpty(const ['city', 'place', 'query', 'q']);
          if (locAlias.isNotEmpty) {
            args['location'] = locAlias;
          }
        }
        break;
      case toolEscalateToCloud:
        if ((args['reason']?.toString().trim() ?? '').isEmpty) {
          final reasonAlias = firstNonEmpty(
            const ['why', 'cause', 'limitation', 'error'],
          );
          args['reason'] = reasonAlias.isNotEmpty
              ? reasonAlias
              : 'Task exceeds on-device model capabilities';
        }
        if ((args['summary']?.toString().trim() ?? '').isEmpty) {
          final summaryAlias = firstNonEmpty(
            const ['brief', 'prompt', 'question', 'context', 'note', 'task', 'query'],
          );
          if (summaryAlias.isNotEmpty) {
            args['summary'] = summaryAlias;
          } else if (fallbackQuestion != null &&
              fallbackQuestion.trim().isNotEmpty) {
            args['summary'] = fallbackQuestion.trim();
          }
        }
        break;
    }
    return args;
  }
}
