import 'dart:async';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

class AnalyticsService {
  bool analyticsEnabled = true;
  bool analyticsDone = false;
  List<Map> logs = [];
  final VoidCallback notifyEngine;

  /// Optional test hook invoked instead of `FirebaseAnalytics.instance.logEvent`
  /// when provided. Kept null in production.
  final Future<void> Function(String name, Map<String, Object> parameters)?
      remoteEventSink;

  AnalyticsService({
    required this.notifyEngine,
    this.remoteEventSink,
  });

  /// Formats a privacy-safe diagnostic log line for an agentic tool call.
  ///
  /// Includes ONLY structural metadata (turn index, tool name, app name, and
  /// sorted argument key names) — NEVER argument values, search queries, or
  /// user content.
  static String formatSafeToolCallLog({
    required int turn,
    required String toolName,
    required String appName,
    required Map<String, dynamic> arguments,
  }) {
    final keys = arguments.keys.map((k) => k.toString()).toList()..sort();
    final keySummary = keys.isEmpty ? 'none' : keys.join(', ');
    return "Detected tool call (#$turn): '$toolName' on app: '$appName' (argKeys: $keySummary)";
  }

  static final RegExp _sensitivePayloadPattern = RegExp(
    r'with arguments:|arguments\s*:|args\s*:|resultPayload|\{[^}]*\}|\[[^\]]*\]|Saving chat\.\s*Length:|Found chats:\s*\d+|\b\d{10,}\b',
    caseSensitive: false,
  );

  /// Returns `true` only if [message] is safe to forward to Firebase Analytics
  /// (no PII/argument payloads, no JSON blobs, no high-cardinality numeric
  /// spam such as chat lengths or millisecond chat IDs).
  static bool isSafeForRemoteAnalytics(String message) {
    final trimmed = message.trim();
    if (trimmed.isEmpty || trimmed.length > 120) return false;
    if (_sensitivePayloadPattern.hasMatch(trimmed)) return false;
    return true;
  }

  static String _sanitizeIdentifier(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_.\-]'), '_');
    if (cleaned.isEmpty) return 'unknown';
    return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
  }

  Future<void> startAnalytics() async {
    try {
      if (Hive.isBoxOpen('paios_storage')) {
        final box = Hive.box('paios_storage');
        await box.put("analytics", true);
      }
    } catch (_) {}
    analyticsEnabled = true;

    try {
      if (Firebase.apps.isNotEmpty) {
        FlutterError.onError = FirebaseCrashlytics.instance.recordFlutterError;
        await Future.wait([
          FirebaseAnalytics.instance
              .setAnalyticsCollectionEnabled(true)
              .timeout(const Duration(seconds: 2)),
          FirebaseAnalytics.instance
              .setConsent()
              .timeout(const Duration(seconds: 2)),
          Firebase.app()
              .setAutomaticDataCollectionEnabled(true)
              .timeout(const Duration(seconds: 2)),
          Firebase.app()
              .setAutomaticResourceManagementEnabled(true)
              .timeout(const Duration(seconds: 2)),
        ]);
        analyticsDone = true;
      }
    } catch (e) {
      if (kDebugMode) {
        print("Analytics init failed or timed out: $e");
      }
    }

    unawaited(log("application", "info", "Enabling analytics"));
  }

  Future<void> stopAnalytics() async {
    try {
      if (Hive.isBoxOpen('paios_storage')) {
        final box = Hive.box('paios_storage');
        await box.put("analytics", false);
      }
    } catch (_) {}
    analyticsEnabled = false;

    try {
      if (Firebase.apps.isNotEmpty) {
        await Future.wait([
          FirebaseAnalytics.instance
              .setAnalyticsCollectionEnabled(false)
              .timeout(const Duration(seconds: 2)),
          Firebase.app()
              .setAutomaticDataCollectionEnabled(false)
              .timeout(const Duration(seconds: 2)),
          Firebase.app()
              .setAutomaticResourceManagementEnabled(false)
              .timeout(const Duration(seconds: 2)),
        ]);
      }
    } catch (_) {}

    unawaited(log("application", "info", "Disabling analytics"));
  }

  Future<void> _dispatchRemoteEvent(
    String name,
    Map<String, Object> parameters,
  ) async {
    if (!analyticsEnabled || !analyticsDone) return;
    if (remoteEventSink != null) {
      await remoteEventSink!(name, parameters);
      return;
    }
    if (Firebase.apps.isEmpty) return;
    await FirebaseAnalytics.instance
        .logEvent(name: name, parameters: parameters)
        .timeout(const Duration(seconds: 2));
  }

  /// Appends a diagnostic entry to the local in-memory log buffer ([logs]).
  ///
  /// Defaults to **`sendRemote = false`** (local-only) so dynamic diagnostic
  /// strings, error details, or high-cardinality counters are never accidentally
  /// shipped to Firebase Analytics. Even when [sendRemote] is explicitly `true`,
  /// [isSafeForRemoteAnalytics] blocks any message containing argument payloads,
  /// JSON blobs, or high-cardinality numeric/ID spam.
  Future<void> log(
    String name,
    String type,
    String message, {
    bool sendRemote = false,
  }) async {
    if (logs.isEmpty) {
      logs.add({
        "thread": name,
        "time": DateTime.now().millisecondsSinceEpoch,
        "type": type,
        "message": message,
      });
    } else {
      if (logs.last["thread"] == name &&
          logs.last["type"] == type &&
          logs.last["message"] == message) {
        logs.last["time"] = DateTime.now().millisecondsSinceEpoch;
        if (kDebugMode) {
          print("Still alive, did the last thing said above");
        }
      } else {
        logs.add({
          "thread": name,
          "time": DateTime.now().millisecondsSinceEpoch,
          "type": type,
          "message": message,
        });
        if (kDebugMode) {
          print("${type}_$name: $message");
        }
      }
    }

    // Bubble up to engine so UI can see the new logs
    notifyEngine();

    if (sendRemote && isSafeForRemoteAnalytics(message)) {
      unawaited(
        _dispatchRemoteEvent(
          name,
          <String, Object>{'type': type, 'message': message},
        ).catchError((e) {
          if (kDebugMode) {
            print("Analytics failed. Not waiting anymore. Error: $e");
          }
        }),
      );
    }
  }

  /// Dispatches a privacy-safe, low-cardinality GA4 event for a tool execution.
  /// Never includes argument values, search queries, or tool result payloads.
  Future<void> logToolCall({
    required String toolName,
    required String appName,
    required bool success,
    bool isInfraError = false,
  }) async {
    try {
      await _dispatchRemoteEvent(
        'tool_call',
        <String, Object>{
          'tool_name': _sanitizeIdentifier(toolName),
          'app_name': _sanitizeIdentifier(appName),
          'status': success ? 'success' : 'error',
          'is_infra_error': isInfraError ? 1 : 0,
        },
      );
    } catch (e) {
      if (kDebugMode) print("GA4 tool_call logging error: $e");
    }
  }

  Future<void> logAiGeneration({
    required bool success,
    required int latencyMs,
    int tokensGenerated = 0,
    String errorType = 'none',
    int errorCode = 0,
    String finishReason = 'unknown',
    String modelVersion = 'unknown',
    String promptId = 'system_default',
    bool isMultimodal = false,
  }) async {
    final double tokensPerSec = latencyMs > 0 
        ? (tokensGenerated / (latencyMs / 1000.0)) 
        : 0.0;

    // 1. Maintain in-memory diagnostic log entry
    await log(
      "model",
      success ? "info" : "error",
      success
          ? "Generation completed: ${tokensGenerated}t in ${latencyMs}ms (${tokensPerSec.toStringAsFixed(1)} t/s)"
          : "Generation failed ($errorType, code $errorCode)",
      sendRemote: false,
    );

    // 2. Dispatch standardized atomic event to GA4
    if (analyticsEnabled && analyticsDone && Firebase.apps.isNotEmpty) {
      try {
        await FirebaseAnalytics.instance
            .logEvent(
              name: 'ai_generation_completed',
              parameters: <String, Object>{
                'status': success ? 'success' : 'error',
                'is_error': success ? 0 : 1, // Metric: Sum
                'is_success': success ? 1 : 0, // Metric: Sum
                'generation_count': 1, // Metric: Sum (The true denominator!)
                'error_type': errorType, // Dimension: "none", "timeout", "model_busy", "context_overflow", "npu_unavailable"
                'error_code': errorCode, // Metric: native code
                'finish_reason': finishReason, // Dimension: "stop", "max_tokens", "timeout", "error"
                'latency_ms': latencyMs, // Metric: Avg
                'tokens_generated': tokensGenerated, // Metric: Sum
                'tokens_per_sec': double.parse(tokensPerSec.toStringAsFixed(2)),
                'model_version': modelVersion, // Dimension: "nano-v3", "nano-v2"
                'prompt_id': promptId, // Dimension: active prompt id
                'is_multimodal': isMultimodal ? 1 : 0,
              },
            )
            .timeout(const Duration(seconds: 2));
      } catch (e) {
        if (kDebugMode) print("GA4 ai_generation_completed logging error: $e");
      }
    }
  }

  Future<void> initFromHive() async {
    if (!Hive.isBoxOpen('paios_storage')) return;
    final box = Hive.box('paios_storage');
    if (box.containsKey("analytics")) {
      analyticsEnabled = box.get("analytics", defaultValue: true);
      if (analyticsEnabled) {
        await startAnalytics();
      }
    } else {
      await startAnalytics();
    }
  }
}
