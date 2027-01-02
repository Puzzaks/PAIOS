part of '../remote_paios_controller.dart';

/// Session pairing, Bearer token verification, and `/health` heartbeat polling
/// for `RemotePaiosController`.
extension _RemotePairingClient on RemotePaiosController {
  // ---------------------------------------------------------------------------
  // Session Pairing & Authentication
  // ---------------------------------------------------------------------------

  void _stopPairingPoll() {
    _pairingPollTimer?.cancel();
    _pairingPollTimer = null;
    _isPairingPollInFlight = false;
  }

  /// Clears stored auth credentials, tears down the SSE stream, and transitions
  /// the controller into pairing-required mode on HTTP 401 responses.
  void _handleUnauthorized() {
    _apiToken = null;
    clearStoredWebToken();
    _sseConnectionGen++;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseResponse?.abort();
    _sseResponse = null;
    _sseConnected = false;
    if (!_requiresPairing) {
      _requiresPairing = true;
    }
    _safeNotify();
  }

  /// Requests a 6-digit pairing code from the PAIOS host
  /// (`POST /paios/v1/pair/request`) and polls `GET /paios/v1/pair/status/<id>`
  /// until the user approves, denies, or the request expires.
  Future<void> _requestPairingImpl({String? deviceName}) async {
    if (_isDisposed) return;
    _stopPairingPoll();
    _isPairingPending = true;
    _pairingError = null;
    _pairingCode = null;
    _pairingRequestId = null;
    _pairingExpiresInSec = null;
    _safeNotify();

    final trimmedLabel = deviceName?.trim() ?? '';
    try {
      final resp = await http
          .post(
            Uri.parse('$_remoteBaseUrl/paios/v1/pair/request'),
            headers: <String, String>{
              ...RemotePaiosController._clientHeaders,
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'label': trimmedLabel.isNotEmpty ? trimmedLabel : 'PAIOS Web UI',
            }),
          )
          .timeout(const Duration(seconds: 8));

      if (_isDisposed) return;
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final requestId = decoded['request_id']?.toString().trim() ?? '';
          final code = decoded['code']?.toString().trim() ?? '';
          final expires = (decoded['expires_in_seconds'] as num?)?.toInt();
          if (requestId.isNotEmpty && code.isNotEmpty) {
            _pairingRequestId = requestId;
            _pairingCode = code;
            _pairingExpiresInSec = expires;
            _pairingError = null;
            _safeNotify();

            _pairingPollTimer = Timer.periodic(
              const Duration(milliseconds: 1500),
              (_) => unawaited(_pollPairingStatus()),
            );
            return;
          }
        }
        _isPairingPending = false;
        _pairingError = 'Unexpected pairing response from host.';
        _safeNotify();
      } else {
        _isPairingPending = false;
        _pairingError =
            'Failed to request pairing code (HTTP ${resp.statusCode}).';
        _safeNotify();
      }
    } catch (_) {
      if (_isDisposed) return;
      _isPairingPending = false;
      _pairingError = 'Could not reach PAIOS host to start pairing.';
      _safeNotify();
    }
  }

  /// Polls `GET /paios/v1/pair/status/:id` and activates the session token once
  /// approved, or surfaces expiration/denial errors.
  Future<void> _pollPairingStatus() async {
    if (_isDisposed ||
        !_isPairingPending ||
        _pairingRequestId == null ||
        _isPairingPollInFlight) {
      return;
    }
    _isPairingPollInFlight = true;
    final currentRequestId = _pairingRequestId!;
    try {
      final resp = await http
          .get(
            Uri.parse(
              '$_remoteBaseUrl/paios/v1/pair/status/${Uri.encodeComponent(currentRequestId)}',
            ),
            headers: RemotePaiosController._clientHeaders,
          )
          .timeout(const Duration(seconds: 5));

      if (_isDisposed || _pairingRequestId != currentRequestId) return;

      if (resp.statusCode == 404) {
        _stopPairingPoll();
        _isPairingPending = false;
        _pairingCode = null;
        _pairingRequestId = null;
        _pairingExpiresInSec = null;
        _pairingError = 'Pairing request expired. Please request a new code.';
        _safeNotify();
        return;
      }

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is! Map) return;
        final status = decoded['status']?.toString().trim().toLowerCase() ?? '';
        if (status == 'pending') {
          final remaining = (decoded['expires_in_seconds'] as num?)?.toInt();
          if (remaining != null && remaining != _pairingExpiresInSec) {
            _pairingExpiresInSec = remaining;
            _safeNotify();
          }
          return;
        }

        if (status == 'approved') {
          _stopPairingPoll();
          final token = decoded['token']?.toString().trim() ?? '';
          if (token.isEmpty) {
            _isPairingPending = false;
            _pairingCode = null;
            _pairingRequestId = null;
            _pairingExpiresInSec = null;
            _pairingError =
                'Pairing was approved, but no session token was returned. Please retry.';
            _safeNotify();
            return;
          }

          saveStoredWebToken(token);
          _apiToken = token;
          _requiresPairing = false;
          _isPairingPending = false;
          _pairingCode = null;
          _pairingRequestId = null;
          _pairingExpiresInSec = null;
          _pairingError = null;
          _safeNotify();

          await Future.wait<void>(<Future<void>>[
            _fetchConfig(),
            _fetchHealth(),
            fetchChats(),
          ]);
          if (!_requiresPairing && !_isDisposed) {
            unawaited(_connectSseEvents());
          }
          return;
        }

        if (status == 'denied' || status == 'expired') {
          _stopPairingPoll();
          _isPairingPending = false;
          _pairingCode = null;
          _pairingRequestId = null;
          _pairingExpiresInSec = null;
          _pairingError = status == 'denied'
              ? 'Pairing request was denied on the host device.'
              : 'Pairing request expired. Please request a new code.';
          _safeNotify();
        }
      }
    } catch (_) {
      // Transient network hiccup; next poll tick will retry.
    } finally {
      _isPairingPollInFlight = false;
    }
  }

  /// Validates and stores a manually pasted Bearer token against the host.
  Future<void> _submitManualTokenImpl(String token) async {
    if (_isDisposed || _isSubmittingManualToken) return;
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      _pairingError = 'Please enter a valid Bearer token.';
      _safeNotify();
      return;
    }

    _isSubmittingManualToken = true;
    _pairingError = null;
    _safeNotify();

    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/paios/v1/config'),
            headers: <String, String>{
              ...RemotePaiosController._clientHeaders,
              'Authorization': 'Bearer $trimmed',
            },
          )
          .timeout(const Duration(seconds: 6));

      if (_isDisposed) return;

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        _stopPairingPoll();
        saveStoredWebToken(trimmed);
        _apiToken = trimmed;
        _requiresPairing = false;
        _isPairingPending = false;
        _pairingCode = null;
        _pairingRequestId = null;
        _pairingExpiresInSec = null;
        _pairingError = null;
        _isSubmittingManualToken = false;
        _safeNotify();

        await Future.wait<void>(<Future<void>>[
          _fetchConfig(),
          _fetchHealth(),
          fetchChats(),
        ]);
        if (!_requiresPairing && !_isDisposed) {
          unawaited(_connectSseEvents());
        }
      } else if (resp.statusCode == 401) {
        _isSubmittingManualToken = false;
        _pairingError = 'Invalid or revoked Bearer token.';
        _safeNotify();
      } else {
        _isSubmittingManualToken = false;
        _pairingError = 'Could not verify token (HTTP ${resp.statusCode}).';
        _safeNotify();
      }
    } catch (_) {
      if (_isDisposed) return;
      _isSubmittingManualToken = false;
      _pairingError = 'Could not reach PAIOS host to verify token.';
      _safeNotify();
    }
  }

  // ---------------------------------------------------------------------------
  // Health & Heartbeat
  // ---------------------------------------------------------------------------

  /// Extracts the best display model name from heterogeneous `/health` fields.
  String _extractModelName(Map<String, dynamic> map) {
    final activeModelName = map['activeModelName'];
    if (activeModelName is String && activeModelName.trim().isNotEmpty) {
      return activeModelName.trim();
    }

    final rawModelInfo = map['modelInfo'];
    if (rawModelInfo is Map) {
      final candidate = rawModelInfo['version'] ??
          rawModelInfo['name'] ??
          rawModelInfo['variant'] ??
          rawModelInfo['model'] ??
          rawModelInfo['status'];
      if (candidate != null && candidate.toString().trim().isNotEmpty) {
        return candidate.toString().trim();
      }
    } else if (rawModelInfo is String && rawModelInfo.trim().isNotEmpty) {
      return rawModelInfo.trim();
    }

    final fallback = map['model'] ?? map['activeModel'];
    if (fallback is String && fallback.trim().isNotEmpty) {
      return fallback.trim();
    }
    return '';
  }

  /// Probes `GET /health` to track host reachability, auth requirements, and
  /// active model status; marks disconnected after 2 consecutive failures.
  Future<void> _fetchHealth({bool isHeartbeat = false}) async {
    if (isHeartbeat && _isHealthPollInFlight) return;
    _isHealthPollInFlight = true;
    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/health'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final online = map['running'] == true || map['ok'] == true;
          final activeModelName = _extractModelName(map);
          final isDemo = map['isDemoMode'] == true;
          final requireAuth = map['requireAuth'] == true;

          final wasDisconnected = _isRemoteDisconnected;
          final wasRequiresPairing = _requiresPairing;
          _consecutiveHealthFailures = 0;
          _isRemoteDisconnected = false;
          _isDemoMode = isDemo;
          _isAiCoreAvailable = online;
          if (requireAuth && (_apiToken == null || _apiToken!.isEmpty)) {
            _requiresPairing = true;
          } else if (!requireAuth && _requiresPairing) {
            _stopPairingPoll();
            _requiresPairing = false;
            _isPairingPending = false;
            _pairingCode = null;
            _pairingRequestId = null;
            _pairingExpiresInSec = null;
            _pairingError = null;
          }
          if (!online) {
            _status = 'unavailable';
          } else if (!isHeartbeat) {
            _isError = false;
            _status = 'available';
          } else if (!_isError && !_isGenerating) {
            _status = 'available';
          }
          if (activeModelName.isNotEmpty) {
            _activeModelName = activeModelName;
            _assistantAuthorLabel = activeModelName;
          }
          if (map['llamaModelLoaded'] is bool) {
            _llamaModelLoaded = map['llamaModelLoaded'] as bool;
          }
          _modelInfo = <String, dynamic>{
            'available': online,
            'status': online ? 'available' : 'unavailable',
            'version': activeModelName.isNotEmpty ? activeModelName : 'PAIOS',
            'isDemoMode': isDemo,
          };
          _safeNotify();

          if (((wasDisconnected && online) ||
                  (wasRequiresPairing && !_requiresPairing)) &&
              !_requiresPairing) {
            unawaited(_fetchConfig());
            unawaited(fetchChats());
            if (_currentChat != '0' && !_isGenerating) {
              unawaited(_refreshActiveChatSilently(_currentChat));
            }
            if (!_sseConnected) {
              unawaited(_connectSseEvents());
            }
          }
          return;
        }
      }
    } catch (_) {
      // Handled below via failure counter.
    } finally {
      _isHealthPollInFlight = false;
    }

    _consecutiveHealthFailures += 1;
    if (_consecutiveHealthFailures >= 2) {
      _isRemoteDisconnected = true;
      _isAiCoreAvailable = false;
      _status = 'unavailable';
      _safeNotify();
    }
  }

  /// Resets health failure counters and re-syncs health, config, chats, and SSE.
  Future<void> _reconnectRemoteImpl() async {
    _consecutiveHealthFailures = 0;
    await _fetchHealth();
    if (_requiresPairing) return;
    await Future.wait<void>(<Future<void>>[
      _fetchConfig(),
      fetchChats(),
    ]);
    if (_requiresPairing) return;
    if (_currentChat != '0' && !_isGenerating) {
      unawaited(_refreshActiveChatSilently(_currentChat));
    }
    if (!_sseConnected) {
      unawaited(_connectSseEvents());
    }
  }
}
