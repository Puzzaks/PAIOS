import 'dart:async';
import 'dart:io';

/// Thrown when an incoming HTTP request body exceeds [maxBytes].
class PayloadTooLargeException implements Exception {
  final int maxBytes;
  const PayloadTooLargeException(this.maxBytes);
}

/// An approved browser or external client session paired via the phone UI.
class PairedWebSession {
  final String id;
  final String label;
  final String remoteIp;
  final String token;
  final DateTime approvedAt;
  DateTime lastSeenAt;

  PairedWebSession({
    required this.id,
    required this.label,
    required this.remoteIp,
    required this.token,
    required this.approvedAt,
    required this.lastSeenAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'label': label,
        'remoteIp': remoteIp,
        'token': token,
        'approvedAt': approvedAt.toIso8601String(),
        'lastSeenAt': lastSeenAt.toIso8601String(),
      };

  static PairedWebSession? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    final token = raw['token']?.toString().trim() ?? '';
    if (id.isEmpty || token.isEmpty) return null;
    final label = raw['label']?.toString().trim() ?? '';
    final remoteIp = raw['remoteIp']?.toString().trim() ?? '127.0.0.1';
    final approvedAt =
        DateTime.tryParse(raw['approvedAt']?.toString() ?? '') ??
            DateTime.now();
    final lastSeenAt =
        DateTime.tryParse(raw['lastSeenAt']?.toString() ?? '') ?? approvedAt;
    return PairedWebSession(
      id: id,
      label: label.isNotEmpty ? label : 'Paired Client',
      remoteIp: remoteIp.isNotEmpty ? remoteIp : '127.0.0.1',
      token: token,
      approvedAt: approvedAt,
      lastSeenAt: lastSeenAt,
    );
  }
}

/// A pending phone-approval pairing request initiated by a Web UI or client.
class PendingPairingRequest {
  final String id;
  final String code;
  final String label;
  final String remoteIp;
  final DateTime createdAt;
  final DateTime expiresAt;
  final Completer<String?> completer = Completer<String?>();
  String status;
  String? sessionId;
  String? _issuedToken;

  PendingPairingRequest({
    required this.id,
    required this.code,
    required this.label,
    required this.remoteIp,
    required this.createdAt,
    required this.expiresAt,
    this.status = 'pending',
  });

  bool get isExpired =>
      status == 'expired' ||
      (status == 'pending' && DateTime.now().isAfter(expiresAt));

  bool get isPending =>
      status == 'pending' && !DateTime.now().isAfter(expiresAt);

  int get remainingSeconds {
    final diff = expiresAt.difference(DateTime.now()).inSeconds;
    return diff > 0 ? diff : 0;
  }

  /// Stores or clears the one-time issued session token.
  void setIssuedToken(String? token) {
    _issuedToken = token;
  }

  /// Returns the newly issued session token once and immediately clears it
  /// from the pending pairing entry so it cannot be re-fetched.
  String? takeIssuedToken() {
    final token = _issuedToken;
    _issuedToken = null;
    return token;
  }
}

/// Stateless HTTP, OpenAI error/finish-reason, stop-sequence, User-Agent,
/// and content-type helpers used by `PaiosLocalAiServer`.
abstract final class ServerHttpHelpers {
  static const String backgroundBlockedMessage =
      'PAIOS is in the background on your phone. Reopen PAIOS in the foreground to run Gemini Nano.';

  /// Maps backend-specific finish codes (AICore numeric codes, llama.cpp strings) to OpenAI values.
  static String normalizeOpenAiFinishReason(String? raw) {
    final trimmed = raw?.trim().toLowerCase() ?? '';
    switch (trimmed) {
      case '':
      case '0':
      case 'null':
      case 'stop':
      case '-100':
        return 'stop';
      case '1':
      case 'max_tokens':
      case 'length':
        return 'length';
      case 'content_filter':
        return 'content_filter';
      default:
        return trimmed;
    }
  }

  /// Returns `true` when `error` indicates Android AICore ErrorCode 30 (background blocked).
  static bool isBackgroundBlockedError(String? error) {
    if (error == null || error.isEmpty) return false;
    final lower = error.toLowerCase();
    return lower.contains('errorcode 30') ||
        lower.contains('background usage is blocked');
  }

  /// Maps transient/unavailable generation errors to HTTP 503 and all others to HTTP 500.
  static int httpStatusForGenerationError(String error) {
    final lower = error.toLowerCase();
    if (isBackgroundBlockedError(error) ||
        lower.contains('init failed') ||
        lower.contains('unavailable') ||
        lower.contains('not initialized') ||
        lower.contains('busy') ||
        lower.contains('timed out') ||
        lower.contains('timeout')) {
      return HttpStatus.serviceUnavailable;
    }
    return HttpStatus.internalServerError;
  }

  static Map<String, dynamic> generationErrorPayload(String error) =>
      <String, dynamic>{
        'error': <String, dynamic>{
          'message': error.trim().isNotEmpty ? error.trim() : 'Generation failed',
          'type': 'server_error',
          'code': 'generation_error',
        },
      };

  static Map<String, dynamic> backgroundBlockedErrorPayload() =>
      <String, dynamic>{
        'error': <String, dynamic>{
          'message': backgroundBlockedMessage,
          'type': 'background_blocked',
          'code': 'aicore_background_blocked',
        },
      };

  /// Derives a friendly human-readable client label from an HTTP `User-Agent`.
  static String parseClientLabel(String userAgent) {
    final ua = userAgent.toLowerCase().trim();
    if (ua.isEmpty) return 'HTTP Client';
    if (ua.contains('android studio')) return 'Android Studio';
    if (ua.contains('jetbrains') ||
        ua.contains('intellij') ||
        ua.contains('pycharm') ||
        ua.contains('webstorm') ||
        ua.contains('clion') ||
        ua.contains('goland') ||
        ua.contains('rider')) {
      return 'JetBrains';
    }
    if (ua.contains('continue') ||
        ua.contains('vscode') ||
        ua.contains('vs code') ||
        ua.contains('visual studio code') ||
        ua.contains('cursor')) {
      return 'VS Code / Continue';
    }
    if (ua.contains('open-webui') ||
        ua.contains('open webui') ||
        ua.contains('openwebui')) {
      return 'Open WebUI';
    }
    if (ua.contains('curl/') || ua.startsWith('curl')) {
      return 'curl';
    }
    if (ua.contains('python') ||
        ua.contains('httpx') ||
        ua.contains('aiohttp') ||
        ua.contains('openai-python') ||
        ua.contains('urllib')) {
      return 'Python';
    }
    if (ua.contains('mozilla/') ||
        ua.contains('chrome/') ||
        ua.contains('safari/') ||
        ua.contains('firefox/') ||
        ua.contains('edg/')) {
      return 'Browser';
    }
    return 'HTTP Client';
  }

  /// Truncates `text` at the earliest matching stop sequence and reports whether one triggered.
  static ({String text, bool stopped}) applyStopSequences(
    String text,
    List<String> stopSeqs,
  ) {
    if (stopSeqs.isEmpty || text.isEmpty) {
      return (text: text, stopped: false);
    }
    int earliestIndex = -1;
    for (final seq in stopSeqs) {
      if (seq.isEmpty) continue;
      final idx = text.indexOf(seq);
      if (idx != -1 && (earliestIndex == -1 || idx < earliestIndex)) {
        earliestIndex = idx;
      }
    }
    if (earliestIndex == -1) {
      return (text: text, stopped: false);
    }
    return (text: text.substring(0, earliestIndex), stopped: true);
  }

  /// Resolves the HTTP `Content-Type` header for a bundled Web UI static asset path.
  static String contentTypeForPath(String assetPath) {
    final lower = assetPath.toLowerCase();
    if (lower.endsWith('.html')) return 'text/html; charset=utf-8';
    if (lower.endsWith('.js') || lower.endsWith('.mjs')) {
      return 'application/javascript; charset=utf-8';
    }
    if (lower.endsWith('.wasm')) return 'application/wasm';
    if (lower.endsWith('.json')) return 'application/json; charset=utf-8';
    if (lower.endsWith('.css')) return 'text/css; charset=utf-8';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    if (lower.endsWith('.ico')) return 'image/x-icon';
    if (lower.endsWith('.ttf')) return 'font/ttf';
    if (lower.endsWith('.otf')) return 'font/otf';
    if (lower.endsWith('.woff2')) return 'font/woff2';
    return 'application/octet-stream';
  }
}
