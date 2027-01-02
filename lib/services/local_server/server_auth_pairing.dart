import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'server_models.dart';

/// Manages API bearer token authentication, CORS validation, and the
/// phone-approved Web UI / client pairing lifecycle for `PaiosLocalAiServer`.
class ServerAuthPairingStore {
  static const int maxPendingPairingRequests = 20;
  static const Duration pairingRequestTtl = Duration(seconds: 120);

  /// Generates `byteCount` cryptographically random bytes encoded as lowercase hex.
  static String generateRandomHex(int byteCount) {
    final rng = Random.secure();
    final buf = StringBuffer();
    for (int i = 0; i < byteCount; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  /// Generates a zero-padded 6-digit numeric pairing code using `Random.secure`.
  static String generateSixDigitCode() {
    final rng = Random.secure();
    return rng.nextInt(1000000).toString().padLeft(6, '0');
  }

  /// Generates a cryptographically secure 32-byte (64-char hex) bearer token.
  static String generateApiToken() => generateRandomHex(32);

  /// Compares two UTF-8 strings in constant time to prevent token timing side-channels.
  static bool constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) return false;
    int diff = 0;
    for (int i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  final void Function() onStateChanged;
  bool _requireAuth;
  String _apiToken;
  final Map<String, PairedWebSession> _pairedSessions =
      <String, PairedWebSession>{};
  final Map<String, PendingPairingRequest> _pendingPairingRequests =
      <String, PendingPairingRequest>{};
  final Map<String, Timer> _pairingExpiryTimers = <String, Timer>{};

  ServerAuthPairingStore({
    bool requireAuth = true,
    String? apiToken,
    required this.onStateChanged,
  })  : _requireAuth = requireAuth,
        _apiToken = (apiToken != null && apiToken.trim().isNotEmpty)
            ? apiToken.trim()
            : generateApiToken();

  bool get requireAuth => _requireAuth;
  set requireAuth(bool value) {
    if (_requireAuth == value) return;
    _requireAuth = value;
    onStateChanged();
  }

  String get apiToken => _apiToken;
  set apiToken(String value) {
    final trimmed = value.trim();
    final next = trimmed.isNotEmpty ? trimmed : generateApiToken();
    if (_apiToken == next) return;
    _apiToken = next;
    onStateChanged();
  }

  /// Generates and installs a fresh cryptographically random bearer token.
  String regenerateApiToken() {
    _apiToken = generateApiToken();
    onStateChanged();
    return _apiToken;
  }

  int get pairedSessionCount => _pairedSessions.length;

  /// Marks overdue pending pairing requests as expired and prunes old completed entries.
  void expireStalePairingRequests() {
    final now = DateTime.now();
    for (final req in _pendingPairingRequests.values) {
      if (req.status == 'pending' && now.isAfter(req.expiresAt)) {
        req.status = 'expired';
        _pairingExpiryTimers.remove(req.id)?.cancel();
        if (!req.completer.isCompleted) {
          req.completer.complete(null);
        }
      }
    }
    final pruneCutoff = now.subtract(const Duration(minutes: 5));
    _pendingPairingRequests.removeWhere(
      (_, req) => req.status != 'pending' && req.createdAt.isBefore(pruneCutoff),
    );
  }

  /// Active pending pairing requests awaiting user approval on the phone.
  List<PendingPairingRequest> get pendingPairingRequests {
    expireStalePairingRequests();
    final list = _pendingPairingRequests.values
        .where((req) => req.isPending)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List<PendingPairingRequest>.unmodifiable(list);
  }

  /// Approved persistent Web UI / client sessions.
  List<PairedWebSession> get pairedSessions {
    final list = _pairedSessions.values.toList()
      ..sort((a, b) => b.lastSeenAt.compareTo(a.lastSeenAt));
    return List<PairedWebSession>.unmodifiable(list);
  }

  /// Creates and registers a new pending pairing request with an expiry timer.
  PendingPairingRequest createPairingRequest({
    required String label,
    required String remoteIp,
  }) {
    expireStalePairingRequests();
    final now = DateTime.now();
    final id = 'pair_${generateRandomHex(12)}';
    final code = generateSixDigitCode();

    final pairingReq = PendingPairingRequest(
      id: id,
      code: code,
      label: label,
      remoteIp: remoteIp,
      createdAt: now,
      expiresAt: now.add(pairingRequestTtl),
    );
    _pendingPairingRequests[id] = pairingReq;

    if (_pendingPairingRequests.length > maxPendingPairingRequests) {
      final sorted = _pendingPairingRequests.entries.toList()
        ..sort((a, b) => b.value.createdAt.compareTo(a.value.createdAt));
      final toDrop = sorted.skip(maxPendingPairingRequests);
      for (final entry in toDrop) {
        _pairingExpiryTimers.remove(entry.key)?.cancel();
        if (!entry.value.completer.isCompleted) {
          entry.value.completer.complete(null);
        }
        _pendingPairingRequests.remove(entry.key);
      }
    }

    _pairingExpiryTimers[id] = Timer(pairingRequestTtl, () {
      _pairingExpiryTimers.remove(id);
      final target = _pendingPairingRequests[id];
      if (target != null && target.status == 'pending') {
        target.status = 'expired';
        if (!target.completer.isCompleted) {
          target.completer.complete(null);
        }
        onStateChanged();
      }
    });

    onStateChanged();
    return pairingReq;
  }

  /// Looks up a pairing request by ID after expiring stale entries.
  PendingPairingRequest? getPairingRequest(String requestId) {
    expireStalePairingRequests();
    return _pendingPairingRequests[requestId];
  }

  /// Approves a pending pairing request, issuing a 32-byte hex session token.
  PairedWebSession? approvePairingRequest(String requestId) {
    expireStalePairingRequests();
    final req = _pendingPairingRequests[requestId];
    if (req == null || !req.isPending) {
      return null;
    }
    _pairingExpiryTimers.remove(requestId)?.cancel();
    final now = DateTime.now();
    final sessionId = 'sess_${generateRandomHex(12)}';
    final token = generateApiToken();
    final session = PairedWebSession(
      id: sessionId,
      label: req.label,
      remoteIp: req.remoteIp,
      token: token,
      approvedAt: now,
      lastSeenAt: now,
    );
    _pairedSessions[sessionId] = session;
    req.status = 'approved';
    req.sessionId = sessionId;
    req.setIssuedToken(token);
    if (!req.completer.isCompleted) {
      req.completer.complete(token);
    }
    onStateChanged();
    return session;
  }

  /// Denies a pending pairing request.
  bool denyPairingRequest(String requestId) {
    expireStalePairingRequests();
    final req = _pendingPairingRequests[requestId];
    if (req == null || !req.isPending) {
      return false;
    }
    _pairingExpiryTimers.remove(requestId)?.cancel();
    req.status = 'denied';
    req.setIssuedToken(null);
    if (!req.completer.isCompleted) {
      req.completer.complete(null);
    }
    onStateChanged();
    return true;
  }

  /// Revokes a single paired session by ID.
  bool revokePairedSession(String sessionId) {
    final removed = _pairedSessions.remove(sessionId);
    if (removed == null) return false;
    onStateChanged();
    return true;
  }

  /// Revokes all paired sessions and returns the number of revoked sessions.
  int revokeAllPairedSessions() {
    final count = _pairedSessions.length;
    if (count == 0) return 0;
    _pairedSessions.clear();
    onStateChanged();
    return count;
  }

  /// Serializes all active paired sessions to a JSON array string for Hive.
  String encodePairedSessionsJson() {
    final list = _pairedSessions.values.map((s) => s.toJson()).toList();
    return jsonEncode(list);
  }

  /// Restores persisted paired sessions from a JSON array string.
  void loadPairedSessionsJson(String? rawJson) {
    _pairedSessions.clear();
    if (rawJson == null || rawJson.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is List) {
        for (final item in decoded) {
          final session = PairedWebSession.tryFromJson(item);
          if (session != null) {
            _pairedSessions[session.id] = session;
          }
        }
      }
    } catch (_) {}
  }

  /// Cancels all active pairing expiry timers (e.g. on server shutdown).
  void cancelExpiryTimers() {
    for (final timer in _pairingExpiryTimers.values) {
      timer.cancel();
    }
    _pairingExpiryTimers.clear();
  }

  /// Returns `true` only for loopback, same-host, or active LAN IP origins.
  bool isAllowedCorsOrigin(
    HttpRequest request,
    String origin, {
    required int activePort,
    required bool allowLan,
    required List<String> cachedLanIps,
  }) {
    final uri = Uri.tryParse(origin.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;

    final originHost = uri.host.toLowerCase();
    if (originHost == 'localhost' ||
        originHost == '127.0.0.1' ||
        originHost == '::1' ||
        originHost == '[::1]') {
      return true;
    }

    final int originPort =
        uri.hasPort ? uri.port : (scheme == 'https' ? 443 : 80);

    final hostHeader = request.headers.host?.trim().toLowerCase();
    final headerPort = request.headers.port ?? 0;
    if (hostHeader != null && hostHeader.isNotEmpty) {
      final effectiveHeaderPort = headerPort > 0 ? headerPort : activePort;
      if (originHost == hostHeader && originPort == effectiveHeaderPort) {
        return true;
      }
    }

    if (allowLan && originPort == activePort) {
      for (final ip in cachedLanIps) {
        if (originHost == ip.toLowerCase()) {
          return true;
        }
      }
    }

    return false;
  }

  /// Applies strict `Access-Control-*` headers when the request `Origin` is allowed.
  void applyCorsHeaders(
    HttpRequest request, {
    required int activePort,
    required bool allowLan,
    required List<String> cachedLanIps,
  }) {
    final response = request.response;
    response.headers.set('Vary', 'Origin');
    final origin = request.headers.value('origin')?.trim();
    if (origin != null &&
        origin.isNotEmpty &&
        isAllowedCorsOrigin(
          request,
          origin,
          activePort: activePort,
          allowLan: allowLan,
          cachedLanIps: cachedLanIps,
        )) {
      response.headers.set('Access-Control-Allow-Origin', origin);
      response.headers.set('Access-Control-Allow-Credentials', 'true');
    }
    response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    response.headers.set(
      'Access-Control-Allow-Headers',
      'Content-Type, Authorization, Accept, X-Session-Id, X-PAIOS-Client',
    );
  }

  /// Returns `true` for API routes that require bearer/session authentication.
  bool requiresAuth(String method, String normalizedPath) {
    if (!_requireAuth) return false;
    if (method == 'OPTIONS') return false;
    if (method == 'GET' && normalizedPath == '/health') return false;
    if (method == 'POST' && normalizedPath == '/paios/v1/pair/request') {
      return false;
    }
    if (method == 'GET' &&
        normalizedPath.startsWith('/paios/v1/pair/status/')) {
      return false;
    }
    if (normalizedPath.startsWith('/v1/') ||
        normalizedPath.startsWith('/paios/v1/') ||
        normalizedPath == '/models' ||
        normalizedPath == '/chat/completions' ||
        normalizedPath == '/completions') {
      return true;
    }
    return false;
  }

  /// Validates `provided` against the master API token and paired sessions in constant time.
  bool validateToken(String provided) {
    if (provided.isEmpty) return false;
    if (constantTimeEquals(provided, _apiToken)) {
      return true;
    }
    for (final session in _pairedSessions.values) {
      if (session.token.isNotEmpty &&
          constantTimeEquals(provided, session.token)) {
        session.lastSeenAt = DateTime.now();
        return true;
      }
    }
    return false;
  }

  /// Authorizes a request via `Authorization: Bearer`, `?token=`, or `paios_token` cookie.
  bool isAuthorized(HttpRequest request) {
    if (!_requireAuth) return true;
    final authHeader =
        request.headers.value(HttpHeaders.authorizationHeader)?.trim() ?? '';
    if (authHeader.length > 7 &&
        authHeader.substring(0, 7).toLowerCase() == 'bearer ') {
      final provided = authHeader.substring(7).trim();
      if (validateToken(provided)) {
        return true;
      }
    }
    final queryToken = request.uri.queryParameters['token']?.trim();
    if (queryToken != null && validateToken(queryToken)) {
      return true;
    }
    for (final cookie in request.cookies) {
      if (cookie.name == 'paios_token' && validateToken(cookie.value)) {
        return true;
      }
    }
    return false;
  }
}
