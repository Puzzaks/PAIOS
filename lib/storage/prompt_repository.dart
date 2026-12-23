import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:flutter/services.dart';
import '../parts/translator.dart';
import 'file_access_service.dart';

class PromptRepository {
  final VoidCallback notifyEngine;
  final Future<void> Function(String, String, String)? logEvent;
  bool newPromptsAvailable = false;
  static const Duration _httpTimeout = Duration(seconds: 5);

  Map<String, dynamic> defaultPrompts = {};
  Map<String, dynamic> userPrompts = {};

  PromptRepository({required this.notifyEngine, this.logEvent});

  Future<void> initFromHive(String url) async {
    final Box<dynamic>? box =
        Hive.isBoxOpen('paios_storage') ? Hive.box('paios_storage') : null;

    // ── 1. Load User Prompts from Hive ──────────────────────────────────────
    final String? storedUserPrompts = box?.get("user_prompts");
    if (storedUserPrompts != null) {
      try {
        userPrompts = Map<String, dynamic>.from(jsonDecode(storedUserPrompts));
      } catch (_) {}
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
              defaultPrompts[item['id'].toString()] =
                  Map<String, dynamic>.from(item);
            }
          }
        } else if (decoded is Map) {
          defaultPrompts.addAll(Map<String, dynamic>.from(decoded));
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
        } catch (_) {}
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
    } catch (_) {}

    // ── 5. Non-Blocking Background GitHub Refresh (Release Mode) ────────────
    if (!kDebugMode && url.isNotEmpty && box != null) {
      unawaited(_refreshPromptsInBackground(url, box, cachedIndex));
    }
  }

  Future<void> _refreshPromptsInBackground(
    String url,
    Box<dynamic> box,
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
              onlineIndex[item['id'].toString()] =
                  Map<String, dynamic>.from(item);
            }
          }
        } else if (onlineData is Map) {
          onlineIndex.addAll(Map<String, dynamic>.from(onlineData));
        }

        if (previousCachedIndex != indexBody) {
          newPromptsAvailable = true;
        }
        await box.put("cached_prompts_index", indexBody);

        final List<Future<void>> tasks = <Future<void>>[];
        for (final String key in onlineIndex.keys) {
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
                await box.put("cached_prompt_$key", promptBody);
              }
            } catch (_) {}
          }());
        }
        await Future.wait(tasks);
        final Map<String, dynamic> mergedPrompts =
            Map<String, dynamic>.from(defaultPrompts);
        mergedPrompts.addAll(onlineIndex);
        defaultPrompts = mergedPrompts;
        notifyEngine();
      }
    } catch (e) {
      if (logEvent != null) {
        await logEvent!(
          "prompt_repo",
          "info",
          "Offline or timeout during background prompt refresh; using cached/bundled prompts ($e)",
        );
      }
    }
  }

  // ── Import: scan the SAF folder for unknown .md files ────────────────────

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
            final id = "user_file_${DateTime.now().millisecondsSinceEpoch}";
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

  Future<void> addUserPrompt(
    String id,
    String name,
    String content,
    String author,
  ) async {
    final oldFilename = userPrompts[id]?["filename"] as String?;
    final newFilename = FileAccessService.nameToFilename(name);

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
      final hasDir = await FileAccessService.hasDirectory();
      if (hasDir) {
        if (oldFilename != null && oldFilename != newFilename) {
          await FileAccessService.renameFile(oldFilename, newFilename);
        }
        await FileAccessService.writeFile(newFilename, content);
      }
    } catch (e) {
      if (kDebugMode) print('[PromptRepository] SAF write error: $e');
    }
  }

  Future<void> deleteUserPrompt(String id) async {
    if (!userPrompts.containsKey(id)) return;
    final filename = userPrompts[id]["filename"] as String?;
    userPrompts.remove(id);
    await _saveUserPrompts();

    if (filename != null) {
      try {
        final hasDir = await FileAccessService.hasDirectory();
        if (hasDir) await FileAccessService.deleteFile(filename);
      } catch (e) {
        if (kDebugMode) print('[PromptRepository] SAF delete error: $e');
      }
    }
  }

  Future<void> cloneDefaultPrompt(String defaultId) async {
    if (!defaultPrompts.containsKey(defaultId)) return;
    final newId = "user_${DateTime.now().millisecondsSinceEpoch}";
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
