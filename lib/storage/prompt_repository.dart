import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../parts/translator.dart';
import 'app_config.dart';
import 'file_access_service.dart';

/// Manages built-in and user-created system prompts across Hive, bundled assets, SAF `.md` folders,
/// and opt-in GitHub sync (never allowing remote sync to overwrite `system_default`).
class PromptRepository {
  final VoidCallback notifyEngine;
  final Future<void> Function(String, String, String)? logEvent;
  final AppConfig? config;
  bool newPromptsAvailable = false;
  static const Duration _httpTimeout = Duration(seconds: 5);
  String _lastSyncUrl = "";

  Map<String, dynamic> defaultPrompts = {};
  Map<String, dynamic> userPrompts = {};

  PromptRepository({
    required this.notifyEngine,
    this.logEvent,
    this.config,
  });

  /// Hydrates user and default prompts from Hive/assets, imports SAF `.md` files, and optionally starts background sync.
  Future<void> initFromHive(String url, {bool? autoSync}) async {
    _lastSyncUrl = url;
    final Box<dynamic>? box =
        Hive.isBoxOpen('paios_storage') ? Hive.box('paios_storage') : null;

    // ── 1. Load User Prompts from Hive ──────────────────────────────────────
    final String? storedUserPrompts = box?.get("user_prompts");
    if (storedUserPrompts != null) {
      try {
        userPrompts = Map<String, dynamic>.from(jsonDecode(storedUserPrompts));
      } catch (e) {
        debugPrint(
          '[PromptRepository] Failed to decode user_prompts from Hive: $e',
        );
      }
    }

    // ── 2. Load Default Prompts Immediately: Bundled baseline + Hive Cache ──
    try {
      final String assetIndex =
          await rootBundle.loadString('assets/prompts/prompts_index.json');
      final decoded = jsonDecode(assetIndex);
      if (decoded is List) {
        defaultPrompts = {
          for (var item in decoded)
            item['id'].toString(): Map<String, dynamic>.from(item as Map)
        };
      } else if (decoded is Map) {
        defaultPrompts = Map<String, dynamic>.from(decoded);
      }
    } catch (e) {
      if (kDebugMode) print("Error parsing asset prompts: $e");
    }

    final String? cachedIndex = box?.get("cached_prompts_index");
    if (cachedIndex != null && cachedIndex.isNotEmpty) {
      try {
        final decoded = jsonDecode(cachedIndex);
        if (decoded is List) {
          for (var item in decoded) {
            if (item is Map && item['id'] != null) {
              final id = item['id'].toString();
              if (id == 'system_default') continue;
              defaultPrompts[id] = Map<String, dynamic>.from(item);
            }
          }
        } else if (decoded is Map) {
          decoded.forEach((key, value) {
            final id = key.toString();
            if (id == 'system_default') return;
            defaultPrompts[id] = value;
          });
        }
      } catch (e) {
        if (kDebugMode) print("Error parsing cached prompts: $e");
      }
    }

    // ── 3. Load Local/Cached Content for Default Prompts Immediately ────────
    for (final String key in defaultPrompts.keys) {
      String? content = box?.get("cached_prompt_$key");
      if (key == 'system_default') {
        try {
          final bundled =
              await rootBundle.loadString('assets/prompts/$key.md');
          if (bundled.trim().isNotEmpty) {
            content = bundled;
            if (box != null && box.get("cached_prompt_$key") != bundled) {
              await box.put("cached_prompt_$key", bundled);
            }
          }
        } catch (e) {
          debugPrint(
            '[PromptRepository] Failed to load bundled asset for $key: $e',
          );
        }
      }
      if (content == null || content.isEmpty) {
        try {
          content = await rootBundle.loadString('assets/prompts/$key.md');
        } catch (_) {
          content = "";
        }
      }
      defaultPrompts[key]["content"] = content;
    }

    // ── 4. Scan SAF directory for new .md files to import ───────────────────
    try {
      await _importFromDirectory().timeout(const Duration(seconds: 2));
    } catch (e) {
      debugPrint(
        '[PromptRepository] SAF directory import timed out or failed: $e',
      );
    }

    // ── 5. Opt-In Non-Blocking Background GitHub Refresh (Release Mode) ─────
    final bool shouldAutoSync = autoSync ??
        (box?.get("autoSyncOnlineResources", defaultValue: false) == true);
    if (shouldAutoSync && !kDebugMode && url.isNotEmpty && box != null) {
      unawaited(_refreshPromptsInBackground(url, box, cachedIndex));
    }
  }

  /// Manually syncs prompt definitions from GitHub when triggered by the user
  /// (e.g. via the "Sync Now" action in Settings). Never overwrites
  /// `system_default`.
  Future<bool> syncNow({String? url}) async {
    final targetUrl = (url != null && url.isNotEmpty) ? url : _lastSyncUrl;
    if (targetUrl.isEmpty) return false;
    final Box<dynamic>? box =
        Hive.isBoxOpen('paios_storage') ? Hive.box('paios_storage') : null;
    final String? previousCachedIndex = box?.get("cached_prompts_index");
    return _refreshPromptsInBackground(targetUrl, box, previousCachedIndex);
  }

  /// Fetches remote prompt definitions and `.md` contents, caching them in Hive while protecting `system_default`.
  Future<bool> _refreshPromptsInBackground(
    String url,
    Box<dynamic>? box,
    String? previousCachedIndex,
  ) async {
    try {
      if (logEvent != null) {
        await logEvent!(
          "prompt_repo",
          "info",
          "Background-fetching prompts from $url/assets/prompts/prompts_index.json",
        );
      }
      final response = await http
          .get(Uri.parse("$url/assets/prompts/prompts_index.json"))
          .timeout(_httpTimeout);
      if (response.statusCode == 200) {
        final String indexBody = utf8.decode(response.bodyBytes);
        final onlineData = jsonDecode(indexBody);
        final Map<String, dynamic> onlineIndex = {};

        if (onlineData is List) {
          for (var item in onlineData) {
            if (item is Map && item['id'] != null) {
              final id = item['id'].toString();
              // Never allow remote `main` to hijack the bundled system prompt.
              if (id == 'system_default') continue;
              onlineIndex[id] = Map<String, dynamic>.from(item);
            }
          }
        } else if (onlineData is Map) {
          onlineData.forEach((key, value) {
            final id = key.toString();
            if (id == 'system_default') return;
            onlineIndex[id] = value is Map
                ? Map<String, dynamic>.from(value)
                : value;
          });
        }

        if (previousCachedIndex != indexBody) {
          newPromptsAvailable = true;
        }
        await box?.put("cached_prompts_index", indexBody);

        final List<Future<void>> tasks = <Future<void>>[];
        for (final String key in onlineIndex.keys) {
          if (key == 'system_default') continue;
          // Preserve existing local content until remote .md finishes downloading
          if (defaultPrompts[key] is Map &&
              defaultPrompts[key]["content"] != null) {
            onlineIndex[key]["content"] = defaultPrompts[key]["content"];
          }
          tasks.add(() async {
            try {
              final promptGet = await http
                  .get(Uri.parse("$url/assets/prompts/$key.md"))
                  .timeout(_httpTimeout);
              if (promptGet.statusCode == 200) {
                final String promptBody = utf8.decode(promptGet.bodyBytes);
                onlineIndex[key]["content"] = promptBody;
                await box?.put("cached_prompt_$key", promptBody);
              }
            } catch (e) {
              debugPrint(
                '[PromptRepository] Failed to fetch remote prompt $key: $e',
              );
            }
          }());
        }
        await Future.wait(tasks);
        onlineIndex.remove('system_default');
        final Map<String, dynamic> mergedPrompts =
            Map<String, dynamic>.from(defaultPrompts);
        mergedPrompts.addAll(onlineIndex);
        defaultPrompts = mergedPrompts;
        notifyEngine();
        return true;
      }
      return false;
    } catch (e) {
      if (logEvent != null) {
        await logEvent!(
          "prompt_repo",
          "info",
          "Offline or timeout during background prompt refresh; using cached/bundled prompts ($e)",
        );
      }
      return false;
    }
  }

  // ── Import: scan the SAF folder for unknown .md files ────────────────────

  /// Scans the user-selected SAF directory for untracked `.md` files and imports them into `userPrompts`.
  Future<void> importFromDirectory() => _importFromDirectory();

  Future<void> _importFromDirectory() async {
    try {
      final hasDir = await FileAccessService.hasDirectory();
      if (!hasDir) return;

      final files = await FileAccessService.listFiles();
      for (final filename in files) {
        final name = FileAccessService.filenameToName(filename);
        final alreadyTracked = userPrompts.values.any(
          (p) => p["filename"] == filename,
        );
        if (!alreadyTracked) {
          final content = await FileAccessService.readFile(filename);
          if (content != null) {
            int ts = DateTime.now().millisecondsSinceEpoch;
            String id = "user_file_$ts";
            while (userPrompts.containsKey(id)) {
              ts++;
              id = "user_file_$ts";
            }
            userPrompts[id] = {
              "id": id,
              "name": name,
              "content": content,
              "author": "User",
              "filename": filename,
              "updated": DateTime.now().millisecondsSinceEpoch.toString(),
            };
          }
        }
      }
      await _saveUserPrompts();
    } catch (e) {
      if (kDebugMode) print('[PromptRepository] _importFromDirectory error: $e');
    }
  }

  // ── Getters ───────────────────────────────────────────────────────────────

  String getPromptContent(String id) {
    if (id.isEmpty) return "";
    if (userPrompts.containsKey(id)) return userPrompts[id]["content"] ?? "";
    if (defaultPrompts.containsKey(id)) {
      return defaultPrompts[id]["content"] ?? "";
    }
    return "";
  }

  String getPromptName(String id) {
    if (userPrompts.containsKey(id)) {
      return userPrompts[id]["name"] ?? "Custom Prompt";
    }
    if (defaultPrompts.containsKey(id)) {
      return defaultPrompts[id]["name"] ?? "System Default";
    }
    return "Unknown Prompt";
  }

  static const Map<String, List<String>> _promptNameKeys = {
    'system_default': ['prompt_default_name', 'prompt_system_default_name'],
    'pirate': ['prompt_pirate_name'],
    'concise': ['prompt_concise_name'],
    'creative': ['prompt_creative_name'],
    'system_old': ['prompt_system_old_name', 'prompt_old_name'],
  };

  static const Map<String, List<String>> _promptDescKeys = {
    'system_default': ['prompt_default_desc', 'prompt_system_default_desc'],
    'pirate': ['prompt_pirate_desc'],
    'concise': ['prompt_concise_desc'],
    'creative': ['prompt_creative_desc'],
    'system_old': ['prompt_system_old_desc', 'prompt_old_desc'],
  };

  static const Map<String, String> _fallbackPromptNames = {
    'system_default': 'Default',
    'pirate': 'Pirate Persona',
    'concise': 'Concise Assistant',
    'creative': 'Creative Assistant',
    'system_old': 'Old prompt',
  };

  static const Map<String, String> _fallbackPromptDescs = {
    'system_default': 'Simple PAIOS prompt.',
    'pirate': 'Answers everything like a pirate.',
    'concise': 'Short, direct responses.',
    'creative': 'Imaginative, expressive responses.',
    'system_old': 'Pre 1.2.0 prompt, made for nano-v2. Barely works.',
  };

  /// Returns a localized display name for built-in prompts when [dict] has a
  /// matching key, falling back safely to bundled metadata; custom user prompts
  /// always return their stored name verbatim.
  String getPromptDisplayName(String id, [Dictionary? dict]) {
    if (userPrompts.containsKey(id)) {
      return userPrompts[id]["name"]?.toString() ?? "Custom Prompt";
    }
    if (dict != null) {
      final keys = _promptNameKeys[id];
      if (keys != null) {
        for (final key in keys) {
          final localized = dict.tryValue(key);
          if (localized != null) return localized;
        }
      }
    }
    if (defaultPrompts.containsKey(id)) {
      final bundledName = defaultPrompts[id]["name"]?.toString();
      if (bundledName != null && bundledName.isNotEmpty) {
        return bundledName;
      }
    }
    return _fallbackPromptNames[id] ?? "Unknown Prompt";
  }

  /// Returns a localized display description for built-in prompts when [dict]
  /// has a matching key, falling back safely to bundled metadata; custom user
  /// prompts return their stored description verbatim.
  String getPromptDisplayDescription(String id, [Dictionary? dict]) {
    if (userPrompts.containsKey(id)) {
      return userPrompts[id]["description"]?.toString() ?? "";
    }
    if (dict != null) {
      final keys = _promptDescKeys[id];
      if (keys != null) {
        for (final key in keys) {
          final localized = dict.tryValue(key);
          if (localized != null) return localized;
        }
      }
    }
    if (defaultPrompts.containsKey(id)) {
      final bundledDesc = defaultPrompts[id]["description"]?.toString();
      if (bundledDesc != null && bundledDesc.isNotEmpty) {
        return bundledDesc;
      }
    }
    return _fallbackPromptDescs[id] ?? "";
  }

  // ── Mutations ─────────────────────────────────────────────────────────────

  /// Saves or updates a user prompt in Hive and mirrors it to the configured SAF folder with collision-free naming.
  Future<void> addUserPrompt(
    String id,
    String name,
    String content,
    String author,
  ) async {
    final oldFilename = userPrompts[id]?["filename"] as String?;
    final otherPromptFilenames = <String>[
      for (final entry in userPrompts.entries)
        if (entry.key != id && entry.value is Map)
          if ((entry.value["filename"] as String?)?.isNotEmpty == true)
            entry.value["filename"] as String,
    ];
    final otherPromptFilenamesLower =
        otherPromptFilenames.map((f) => f.trim().toLowerCase()).toSet();

    bool hasDir = false;
    final existingFilenames = <String>[...otherPromptFilenames];
    try {
      hasDir = await FileAccessService.hasDirectory();
      if (hasDir) {
        final dirFiles = await FileAccessService.listFiles();
        for (final f in dirFiles) {
          final isOwnOldFile = oldFilename != null &&
              f.trim().toLowerCase() == oldFilename.trim().toLowerCase() &&
              !otherPromptFilenamesLower.contains(oldFilename.trim().toLowerCase());
          if (!isOwnOldFile) {
            existingFilenames.add(f);
          }
        }
      }
    } catch (e) {
      debugPrint('[PromptRepository] Failed to list SAF directory files: $e');
    }

    final desiredBase = FileAccessService.nameToFilename(name);
    final bool canReuseOldFilename = oldFilename != null &&
        oldFilename.trim().toLowerCase() == desiredBase.toLowerCase() &&
        !otherPromptFilenamesLower.contains(oldFilename.trim().toLowerCase());
    final newFilename = canReuseOldFilename
        ? oldFilename
        : FileAccessService.uniqueFilename(name, existingFilenames);

    userPrompts[id] = {
      "id": id,
      "name": name,
      "content": content,
      "author": author,
      "filename": newFilename,
      "updated": DateTime.now().millisecondsSinceEpoch.toString(),
    };
    await _saveUserPrompts();

    try {
      if (hasDir) {
        final bool oldFilenameShared = oldFilename != null &&
            otherPromptFilenamesLower.contains(oldFilename.trim().toLowerCase());
        if (oldFilename != null &&
            oldFilename != newFilename &&
            !oldFilenameShared) {
          await FileAccessService.renameFile(oldFilename, newFilename);
        }
        await FileAccessService.writeFile(newFilename, content);
      }
    } catch (e) {
      if (kDebugMode) print('[PromptRepository] SAF write error: $e');
    }
  }

  /// Deletes a user prompt from Hive and SAF, resetting `defaultPromptId` to `'system_default'` if it was active.
  Future<void> deleteUserPrompt(String id) async {
    if (!userPrompts.containsKey(id)) return;
    final filename = userPrompts[id]["filename"] as String?;
    userPrompts.remove(id);
    await _saveUserPrompts();

    // Reset defaultPromptId to 'system_default' if the deleted prompt was active (#69)
    if (config != null && config!.defaultPromptId == id) {
      config!.defaultPromptId = 'system_default';
      if (Hive.isBoxOpen('paios_storage')) {
        await Hive.box('paios_storage').put('defaultPromptId', 'system_default');
      }
      await config!.syncToPrefs();
      notifyEngine();
    } else {
      if (Hive.isBoxOpen('paios_storage')) {
        final box = Hive.box('paios_storage');
        if (box.get('defaultPromptId') == id) {
          await box.put('defaultPromptId', 'system_default');
        }
      }
      try {
        final prefs = await SharedPreferences.getInstance()
            .timeout(const Duration(seconds: 2));
        if (prefs.getString('defaultPromptId') == id) {
          await prefs.setString('defaultPromptId', 'system_default');
        }
      } catch (e) {
        debugPrint(
          '[PromptRepository] Failed to reset defaultPromptId in SharedPreferences: $e',
        );
      }
    }

    if (filename != null) {
      final stillReferenced = userPrompts.values.any(
        (p) =>
            p is Map &&
            (p["filename"] as String?)?.trim().toLowerCase() ==
                filename.trim().toLowerCase(),
      );
      if (!stillReferenced) {
        try {
          final hasDir = await FileAccessService.hasDirectory();
          if (hasDir) await FileAccessService.deleteFile(filename);
        } catch (e) {
          if (kDebugMode) print('[PromptRepository] SAF delete error: $e');
        }
      }
    }
  }

  /// Creates an editable user copy of a built-in prompt identified by `defaultId`.
  Future<void> cloneDefaultPrompt(String defaultId) async {
    if (!defaultPrompts.containsKey(defaultId)) return;
    int ts = DateTime.now().millisecondsSinceEpoch;
    String newId = "user_$ts";
    while (userPrompts.containsKey(newId)) {
      ts++;
      newId = "user_$ts";
    }
    final name = "${defaultPrompts[defaultId]["name"]} (Copy)";
    final content = defaultPrompts[defaultId]["content"] ?? "";
    await addUserPrompt(newId, name, content, "User");
  }

  Future<void> _saveUserPrompts() async {
    final box = Hive.box('paios_storage');
    await box.put("user_prompts", jsonEncode(userPrompts));
    notifyEngine();
  }
}
