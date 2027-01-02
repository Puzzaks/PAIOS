import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One-time migration utility that transfers legacy `SharedPreferences` keys into Hive (`paios_storage`)
/// while preserving keys still required by native Android components.
class MigrationService {
  static const String boxName = 'paios_storage';
  static const String migrationFlag = 'migration_completed';

  /// Keys owned by native Android components, assistant overlay, backup agent,
  /// or extension toggles that must remain in [SharedPreferences] and never be
  /// removed during legacy migration.
  static const Set<String> _preservedNativeKeys = <String>{
    'pending_assistant_chats',
    'allow_cloud_backup',
    'mesh_allow_all_new',
    'defaultPromptId',
    'defaultPromptContent',
    'autoArchiveAssistantChats',
    'searxng_instance_url',
  };

  static bool _shouldPreserveInPrefs(String key) {
    if (_preservedNativeKeys.contains(key)) return true;
    if (key.startsWith('mesh_extension_')) return true;
    if (key.startsWith('theme_color_')) return true;
    return false;
  }

  static bool _hasNonEmptyHiveValue(dynamic val) {
    if (val == null) return false;
    if (val is String) {
      final trimmed = val.trim();
      return trimmed.isNotEmpty && trimmed != '{}' && trimmed != '[]';
    }
    if (val is Iterable) return val.isNotEmpty;
    if (val is Map) return val.isNotEmpty;
    return true;
  }

  /// Executes and verifies the legacy `SharedPreferences` -> Hive migration if not yet completed.
  ///
  /// Retains original `SharedPreferences` entries if verification fails, and never removes preserved native keys.
  static Future<void> initiateMigration() async {
    if (!Hive.isBoxOpen(boxName)) {
      await Hive.initFlutter();
      await Hive.openBox(boxName);
    }
    final box = Hive.box(boxName);

    // If migration already happened, skip.
    if (box.get(migrationFlag, defaultValue: false) == true) {
      if (kDebugMode) {
        print("[HIVE MIGRATION] Migration already completed. Booting straight from Hive.");
      }
      return;
    }

    if (kDebugMode) {
      print("[HIVE MIGRATION] WARNING: Starting SharedPreferences to Hive migration. Older data will be transferred and validated.");
    }

    try {
      final prefs = await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 3));
      final keys = prefs.getKeys();

      if (keys.isEmpty) {
        if (kDebugMode) {
          print("[HIVE MIGRATION] No SharedPreferences data found. Fresh install confirmed. Marking migration complete.");
        }
        await box.put(migrationFlag, true);
        return;
      }

      final List<String> migratedKeys = <String>[];

      // Migrate legacy keys from SharedPreferences to Hive without overwriting
      // existing non-empty Hive values on retry.
      for (final String key in keys) {
        if (_shouldPreserveInPrefs(key)) continue;
        final value = prefs.get(key);
        if (value == null) continue;
        if (box.containsKey(key) && _hasNonEmptyHiveValue(box.get(key))) {
          if (kDebugMode) {
            print("[HIVE MIGRATION] Skipping key '$key' (already non-empty in Hive).");
          }
          continue;
        }
        await box.put(key, value);
        migratedKeys.add(key);
      }

      // Verify only the keys we actually migrated into Hive
      bool verificationPassed = true;
      for (final String key in migratedKeys) {
        final hiveValue = box.get(key);
        final prefValue = prefs.get(key);

        if (hiveValue == null && prefValue != null) {
          verificationPassed = false;
          if (kDebugMode) print("[HIVE MIGRATION] Verification failed! Key '$key' was not found in Hive.");
          break;
        }

        // We use strings, bools, ints, doubles, etc. Normal equality works here.
        if (hiveValue != prefValue) {
          // Special handle for List<String> which is a bit wonky with equality sometimes
          if (hiveValue is List && prefValue is List) {
            if (hiveValue.length != prefValue.length) {
              verificationPassed = false;
              if (kDebugMode) print("[HIVE MIGRATION] Verification failed for key '$key': List length mismatch.");
              break;
            } else {
              for (int i = 0; i < hiveValue.length; i++) {
                if (hiveValue[i] != prefValue[i]) {
                  verificationPassed = false;
                  if (kDebugMode) print("[HIVE MIGRATION] Verification failed for key '$key': List element mismatch at index $i.");
                  break;
                }
              }
            }
          } else {
            verificationPassed = false;
            if (kDebugMode) print("[HIVE MIGRATION] Verification failed for key '$key': $hiveValue != $prefValue");
            break;
          }
        }
      }

      if (verificationPassed) {
        if (kDebugMode) {
          print("[HIVE MIGRATION] SUCCESS! Verified ${migratedKeys.length} legacy keys. Removing only migrated legacy keys from SharedPreferences.");
        }
        // Successfully migrated
        await box.put(migrationFlag, true);
        for (final String key in migratedKeys) {
          await prefs.remove(key);
        }
      } else {
        if (kDebugMode) {
          print("[HIVE MIGRATION] CRITICAL FAILURE. Verification failed. Retaining SharedPreferences for fallback and safety.");
        }
      }
    } catch (e) {
      if (kDebugMode) {
        print("[HIVE MIGRATION] SharedPreferences unavailable or timed out ($e). Continuing with Hive.");
      }
    }
  }
}
