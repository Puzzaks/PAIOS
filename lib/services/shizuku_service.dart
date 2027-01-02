import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Immutable snapshot of optional Shizuku integration state on Android.
@immutable
class ShizukuStatus {
  final bool installed;
  final bool binderAlive;
  final bool permissionGranted;
  final int uid;
  final int version;

  const ShizukuStatus({
    required this.installed,
    required this.binderAlive,
    required this.permissionGranted,
    required this.uid,
    required this.version,
  });

  const ShizukuStatus.unavailable()
      : installed = false,
        binderAlive = false,
        permissionGranted = false,
        uid = -1,
        version = -1;

  bool get isReady => binderAlive && permissionGranted;

  static bool _asBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == 'true' || lower == '1';
    }
    return false;
  }

  static int _asInt(dynamic value, {int fallback = -1}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? fallback;
    return fallback;
  }

  factory ShizukuStatus.fromMap(Map<dynamic, dynamic> map) {
    return ShizukuStatus(
      installed: _asBool(map['installed']),
      binderAlive: _asBool(map['binderAlive']),
      permissionGranted: _asBool(map['permissionGranted']),
      uid: _asInt(map['uid']),
      version: _asInt(map['version']),
    );
  }
}

/// Immutable result returned by [ShizukuService] shell actions.
@immutable
class ShizukuActionResult {
  final bool ok;
  final String output;
  final String? error;
  final int availBeforeBytes;
  final int availAfterBytes;

  const ShizukuActionResult({
    required this.ok,
    this.output = '',
    this.error,
    this.availBeforeBytes = 0,
    this.availAfterBytes = 0,
  });

  const ShizukuActionResult.failed(String message)
      : ok = false,
        output = '',
        error = message,
        availBeforeBytes = 0,
        availAfterBytes = 0;

  int get reclaimedBytes =>
      availAfterBytes > availBeforeBytes ? (availAfterBytes - availBeforeBytes) : 0;

  static bool _asBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == 'true' || lower == '1';
    }
    return false;
  }

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  factory ShizukuActionResult.fromMap(Map<dynamic, dynamic> map) {
    final dynamic rawError = map['error'];
    final String? errorStr =
        rawError == null || rawError.toString().trim().isEmpty
            ? null
            : rawError.toString().trim();
    return ShizukuActionResult(
      ok: _asBool(map['ok']),
      output: (map['output'] ?? '').toString(),
      error: errorStr,
      availBeforeBytes: _asInt(map['availBeforeBytes']),
      availAfterBytes: _asInt(map['availAfterBytes']),
    );
  }
}

/// Optional Android Shizuku bridge backed by `PaiosShizukuPlugin`.
///
/// Always a safe no-op on non-Android platforms or when the native plugin is
/// unavailable (e.g. widget/unit tests).
class ShizukuService {
  ShizukuService._();

  static final ShizukuService instance = ShizukuService._();

  static const MethodChannel _channel =
      MethodChannel('page.puzzak.paios/shizuku');

  bool get _isSupportedPlatform {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  /// Queries Shizuku installation, binder liveness, and permission grant status.
  Future<ShizukuStatus> getStatus() async {
    if (!_isSupportedPlatform) {
      return const ShizukuStatus.unavailable();
    }
    try {
      final dynamic result = await _channel.invokeMethod<dynamic>('getStatus');
      if (result is Map) {
        return ShizukuStatus.fromMap(result);
      }
      return const ShizukuStatus.unavailable();
    } catch (e) {
      debugPrint('[PAIOS] Shizuku getStatus failed: $e');
      return const ShizukuStatus.unavailable();
    }
  }

  /// Prompts the user to grant Shizuku binder permission to PAIOS on Android.
  Future<bool> requestPermission() async {
    if (!_isSupportedPlatform) {
      return false;
    }
    try {
      final dynamic result =
          await _channel.invokeMethod<dynamic>('requestPermission');
      return result == true;
    } catch (e) {
      debugPrint('[PAIOS] Shizuku requestPermission failed: $e');
      return false;
    }
  }

  Future<ShizukuActionResult> _runAction(String action) async {
    if (!_isSupportedPlatform) {
      return const ShizukuActionResult.failed('Unavailable on this platform');
    }
    try {
      final dynamic result = await _channel.invokeMethod<dynamic>(
        'runAction',
        <String, dynamic>{'action': action},
      );
      if (result is Map) {
        return ShizukuActionResult.fromMap(result);
      }
      return const ShizukuActionResult.failed('Invalid response from plugin');
    } catch (e) {
      debugPrint('[PAIOS] Shizuku runAction($action) failed: $e');
      return ShizukuActionResult.failed(e.toString());
    }
  }

  /// Runs the Shizuku action to trim/reclaim background app RAM before loading large GGUFs.
  Future<ShizukuActionResult> reclaimBackgroundRam() =>
      _runAction('reclaim_ram');

  /// Adds PAIOS to Android's Doze battery-optimization whitelist via Shizuku.
  Future<ShizukuActionResult> whitelistFromDoze() =>
      _runAction('doze_whitelist');

  /// Reads `/proc/meminfo` diagnostics via Shizuku.
  Future<ShizukuActionResult> readMeminfo() => _runAction('meminfo');

  /// Captures recent Android logcat lines via Shizuku for diagnostics.
  Future<ShizukuActionResult> readLogcat() => _runAction('logcat');
}
